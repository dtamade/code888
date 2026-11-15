# 长期机制第 36 轮（R-B44）：消除剩余跨锁三段式

## 来源
R-B43 给 `TOpsShared` 加了锁，但只堵了 mirror 那条路。收尾时我复查了
所有审批表访问点，发现**还有三处**仍是「读整表 → 改 → 写回」：

1. `TRuntimeBridge.PermissionsClear`（本地 `/permissions clear`）
2. `TAgentServer.HandlePermissionAlwaysList`（远端列举）
3. `TAgentServer.HandlePermissionAlwaysClear`（远端撤销）

它们的 `Get`/`Set` 各自持锁，但**组合**不原子：between Get 与 Set 期间
turn 线程可能 `ApprovalPutAlways` 写入的键会被整体覆盖丢失。R-B43 的锁
只保证单次调用安全，不保证「读改写」事务性。

## 设计
1. **协议层新增原子按序号删除**
   `ApprovalStoreClearAlwaysAt(Store, AIndex)`：0 = 全清，n = 第 n 条
   （1-based，序同 `ApprovalStoreAlwaysKeys`），越界/坏值返回 0。
2. **`TOpsShared` 新增两个原子只读/写入面**
   - `ApprovalAlwaysKeys`：锁内取 always 键集（值拷贝）
   - `ApprovalClearAlwaysAt`：锁内按序号删
3. **装配面透传**：`TRuntimeCluster` / `TRuntimeAssemblyPort` 同名两法。
4. **四处调用点全部改原子面**：bridge 的 list/clear、server 的 list/clear。
5. **`GetApproval` 标 `deprecated`**：它是值拷贝，锁外改再 `SetApproval`
   会丢并发写。保留给「整表替换」（装配/测试），新代码用原子面。
   加 `deprecated` 后编译**零警告**，说明生产已无私自使用的点。

## 为什么不在 `GetApproval` 里返回受保护的代理
技术上可以（返回一个持锁的视图对象），但会把 record 变成 class，
波及 `TApprovalStore` 的所有按值传递点（协议编解码、测试夹具、外部
预置表）。收益不抵改动面；`deprecated` + 原子面已消除隐患。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：`ApprovalStore` 的变更都在会话互斥内一次完成。
- **opencode**：permission 状态服务端单点，客户端不读整表。
- **grok-build**：permission 表操作都是原子方法，不外泄容器。
- **deepseek-harness**：approval 状态由事件串行化，无跨锁读改写。
结论：可变的容器不要外泄「读整表再写回」的能力。

## 改动文件
- `src/code888.protocol.types.pas` / `protocol.pas`：
  `ApprovalStoreClearAlwaysAt`
- `src/code888.runtime.ops.pas`：`ApprovalAlwaysKeys` /
  `ApprovalClearAlwaysAt` / `GetApproval` deprecated 标注
- `src/code888.runtime.cluster.pas` / `runtime.ports.pas`：透传
- `src/code888.tui.runtimeport.pas`：list/clear 改原子面
- `src/code888.server.agent.pas`：两个 handle 改原子面
- `tests/protocol/test_protocol.lpr`：`approval store clear-at`

## 门测
- `test_protocol` **84/0**（+`approval store clear-at`：按序删、越界 0、
  负数 0、全清 2 条、全清幂等、精确键存活）
- `test_agent` 151/0、`test_tui_session` 254/0、`test_permission` 130/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_loop` 138/0、
  `test_phase1` 241/0
- `check-modules` / `docs-check` PASS、GEN **3948**
- **负向验证**：把 `ClearAlwaysAt` 的索引改成恒取第 0 条 →
  `first kept: expected exec:a, actual exec:b` 红；还原绿
- `deprecated` 标注后编译零警告（生产无残留私有用法）

## 观察项
- `ApprovalStoreClearAlwaysAt` 越界返回 0，与「空表全清返回 0」不可区分；
  server 侧先用 `ApprovalAlwaysKeys` 做只读越界校验再删（两段之间仍有
  微小窗口，但最坏是删到别的下标而非覆盖整表——风险等级显著下降）。
- 若将来要求「越界与空表可区分」，可改返回 `(removed, ok)` 二元组；
  当前调用方语义已够用。
- `ApprovalStoreMirrorAlways` 满表 fail-closed 丢多余键、未回滚（沿用
  R-B43 登记）。

## 纪律
不放宽功能断言/阈值；负向验证必做；提交用显式文件列表；
`v0.1.0` tag 不动。
