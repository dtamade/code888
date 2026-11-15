# 长期机制第 37 轮（R-B45）：镜像全成或全回滚

## 来源
R-B42 引入 `ApprovalStoreMirrorAlways` 时留了一条观察项：满表时
「fail-closed 丢弃多余键，不回滚已写入项」。R-B44 收尾时我把它列为
待办，这轮做掉。

**为什么这是真问题**：镜像语义是「本地 always 表 = 远端 always 表」。
如果满表时写入一部分就停，本地会得到一个**既不是远端、也不是本地**
的第三种状态：

- 用户以为远端授权已同步，断链切回本地态后发现部分生效、部分消失；
- `/permissions` 列表显示的是半镜像，与实际裁决不一致；
- 没有任何错误信号（此前函数返回 void）。

## 设计
1. **签名改为返回 Boolean**：`ApprovalStoreMirrorAlways(...): Boolean`，
   `False` = 满表且**一字未改**（全回滚）。
2. **预检上限**：先算 `非 always 条目数 + 键集非空元素数`，
   超过 4096 直接 `Exit(False)`，store 完全不动。
   注：键集内重复键在 `ApprovalStorePutAlways` 里是覆盖（不新增槽位），
   所以这个预检是**保守上界**——宁可多拒一次，也不做半镜像。
3. **空键跳过**：`AKeys[I] = ''` 不入表（此前会塞进一个空键槽，属缺陷）。
4. **整链透传 Boolean**：`TOpsShared.ApprovalMirrorAlways` →
   `TRuntimeCluster.MirrorApprovalAlways` →
   `TRuntimeAssemblyPort.MirrorApprovalAlways` →
   `TRuntimeBridge.MirrorPermissions` ⇄ `IPort.MirrorPermissions`。
5. **UI 必须报告失败**：loop 的 TCP/UDS 两条镜像分支在 `False` 时给出
   `daemon: grants listed but local mirror full`，**不再假装成功**。
   这是本轮最有价值的一条——静默半镜像正是最难查的 bug。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：session grant 写入是事务性提交，失败即整体不生效。
- **opencode**：permission 状态服务端单点，客户端镜像失败会重试而非部分写。
- **grok-build**：permission 表更新走单一 setter，无部分应用。
- **deepseek-harness**：approval 状态由事件串行化，原子交付。
结论：跨端状态同步不通容忍「部分成功」；要么整份生效，要么明确失败。

## 改动文件
- `src/code888.protocol.types.pas` / `protocol.pas`：签名 + 预检 + 空键跳过
- `src/code888.runtime.ops.pas` / `cluster.pas` / `ports.pas`：Boolean 透传
- `src/code888.tui.port.pas`：端口签名
- `src/code888.tui.runtimeport.pas`：bridge 返回真实结果
- `src/code888.tui.loop.pas`：TCP/UDS 两分支报告镜像失败
- `tests/protocol/test_protocol.lpr`：`approval store mirror rollback`
- `tests/tui/tuitest.fakeport.pas`：`FakeMirrorOk` 可控桩

## 门测
- `test_protocol` **85/0**（+`approval store mirror rollback`：
  4097 个键 → `False` 且 store 完全不变、原始 always 与精确键都在；
  4096 个键 → `True` 且全部镜像、精确键存活）
- `test_agent` 151/0、`test_tui_session` 254/0、`test_permission` 130/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_loop` 138/0、
  `test_phase1` 241/0
- `check-modules` / `docs-check` PASS、GEN **3949**
- **负向验证**：删掉 `if LNeed > 4096 then Exit` → `oversize rejected` 红；还原绿

## 观察项
- 预检是保守上界（不去重）：键集含大量重复时会误拒。当前调用方传的
  是 `ApprovalStoreAlwaysKeys` 的输出（天然去重），不构成实际问题；
  若将来有重复输入，需改成先去重再判。
- 满表阈值 4096 与 `ApprovalStorePut` / `PutAlways` 同源，未引入新常量。
- 静默半镜像已消除，但「远端张数与本地容纳能力」极端不匹配时用户只能
  看到错误提示；此属容量设计问题，登记不做。

## 纪律
不放宽功能断言/阈值；负向验证必做；提交用显式文件列表；
`v0.1.0` tag 不动。
