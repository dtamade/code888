# 长期机制第 35 轮（R-B43）：审批表并发加固

## 来源
R-B42 结束时我在 `PLAN §观察项` 记了一条：`TOpsShared` 的审批表与 turn
的 `ApprovalPutAlways` 并发窗口未加锁。这轮把它当正式缺口处理——因为
R-B37/R-B41/R-B42 已经把「TUI 侧读改写审批表」变成常态路径：

- turn 线程：`ApprovalPutAlways`（用户点「始终允许」）
- TUI 线程：`GetApprovalStore` → 改 → `SetApprovalStore`（远端镜像）

两条路径都在动 `FApproval.Entries`（动态数组）。无锁时 `SetLength` 与
读取并发 = 典型的悬垂/半更新。

## 设计
1. **`TOpsShared` 内加 `FMuApproval: INativeMutex`**（`nextpas.core.sync`），
   六个公开面全部持锁：
   `SetApproval` / `GetApproval` / `ApprovalHas` / `ApprovalPut` /
   `ApprovalPutAlways` / `ApprovalMirrorAlways`。
2. **新增原子镜像** `ApprovalMirrorAlways`：读-改-写在同一把锁内完成。
   此前 bridge 是 `GetApproval` → 改 → `SetApproval` 三段**跨锁**，会覆盖
   并发 turn 写入——这正是 R-B42 埋下的隐患。
3. **装配面透传**：`TRuntimeCluster.MirrorApprovalAlways` /
   `ApprovalPutAlways` / `ApprovalHas` → `TRuntimeAssemblyPort` 同名三法 →
   `TRuntimeBridge.MirrorPermissions` 直接调原子版（不再自己 Get/Set）。
4. **测试要用原子入口**：本刀的压测一开始自己也犯了 Get→改→Set 的错，
   导致「产品有锁、测试绕过锁」的假红。

## 门测设计（这轮最花时间的地方）
`test_phase1` 新增 `approval concurrency`：

- 直造 `TOpsShared`（锁的唯一持有者，不牵 runtime 装配）
- 一个 worker 线程持续 `ApprovalPutAlways('exec:genN')` 最多 3000 次
- 主线程 800 次 `ApprovalMirrorAlways(['exec:mirrorN'])`
- **每次镜像后**读取快照，断言：
  - 表结构连贯（always 键数 1..2 —— writer 可能刚写一个）
  - 当前镜像键可见
  - **`exec:mirror*` 族恰好 1 个**（撕裂检测：读到 2 个说明读到了
    半更新的旧+新数组）

### 负向验证（三轮迭代才做对）
| 版本 | 正向 | 负向（去锁） | 结论 |
|---|---|---|---|
| v1（bridge 里写循环、测试抄一遍） | 绿 | **绿** | 恒真断言，无效 |
| v2（下沉协议层，测试断言 `n=1`） | 偶红 | 偶红 | 断言与并发语义冲突 |
| v3（撕裂检测 + 800×3000） | 3/3 绿 | **4/4 红**（3 断言失败 + 1 AV） | 有效 |

另外修掉三个**测试自身**的缺陷：
- `SubmitDirect(@Ctx, …)` 传栈地址，teardown 后 worker 仍在用 → AV
  （改堆 life cycle + `Done` 事件 + `ShutdownTimeout` 双保险）
- `Pool := nil` 不保证线程结束（需 `ShutdownTimeout`）
- 预置精确键用 `Get→改→Set`（正是要消除的模式）

## 四家对照（实现不 `uses` 对照仓）
- **codex**：`ApprovalStore` 在会话结构内，访问走会话互斥。
- **opencode**：permission 状态由 server 单点维护，客户端只有只读投影。
- **grok-build**：permission 表在 ACP 会话侧，带锁。
- **deepseek-harness**：approval 状态经会话事件串行化。
结论：可变审批表必须与它的读者同锁；本仓此前靠「碰巧单线程」活着。

## 改动文件
- `src/code888.runtime.ops.pas`：`FMuApproval` + 六面持锁 +
  `ApprovalMirrorAlways`
- `src/code888.runtime.cluster.pas`：三法透传
- `src/code888.runtime.ports.pas`：装配面三法
- `src/code888.tui.runtimeport.pas`：`MirrorPermissions` 改原子调用
- `tests/phase1/test_phase1.lpr`：并发压测（含撕裂检测）
- `scripts/module-allowlist.txt`：regen（新增 `nextpas.core.sync` 边）

## 门测
- `test_phase1` **241/0**（+`approval concurrency (R-B43)`，正向 3/3 稳定）
- 负向：去掉 `ApprovalMirrorAlways` 的锁 → 4/4 红
  （`exactly one mirror key` 失败 3 次 + 1 次 AV）
- `test_protocol` 83/0、`test_permission` 130/0、`test_tools` 395/0、
  `test_tui_session` 254/0、`test_agent` 151/0、`test_layout` 15/0、
  `test_loop` 138/0
- `check-modules` PASS（regen）、`docs-check` PASS、GEN **3947**
- `FULL=1 make check` **RC=0**

## 观察项
- `GetApproval` 返回**值拷贝**：调用方在锁外改动它再 `SetApproval` 会覆盖
  并发写入。这是 API 陷阱，已在注释与门测注释里写明；后续可考虑把
  `Get/Set` 标 deprecated，只留原子面。
- 锁粒度是整表：正确但粗。当前调用频率极低（人点按钮），不值得细分。
- `ApprovalStoreMirrorAlways` 满表时 fail-closed 丢多余键（沿
  `ApprovalStorePutAlways` 哲学），未回滚已写入项——极端场景下会得到
  部分镜像。已在 PLAN 登记。

## 纪律
不放宽功能断言/阈值；负向验证必做（本轮花三轮才做出有效负向）；
提交用显式文件列表；`v0.1.0` tag 不动。
