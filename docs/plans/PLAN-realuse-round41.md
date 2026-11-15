# 长期机制第 41 轮（R-B49）：自查上一批改动，区分真缺陷与防御性加固

## 动机
R-B44～R-B48 推进很快。这轮不加功能，只**审计自己刚写的代码**——快速
迭代最容易留下隐性缺陷，而且我自己写的测试可能根本没覆盖到。

## 审计发现

### 发现 1（真实缺陷）：bridge 回执可能报错键名
`TRuntimeBridge.PermissionsClear` 原实现：

```
LKeys := Assembly.ApprovalAlwaysKeys;      // 第一次拿锁
LKey := LKeys[AIndex - 1];                 // 缓存名字
LRemoved := Assembly.ClearApprovalAlwaysAtEx(AIndex, LOk);  // 第二次拿锁
```

两次锁获取之间，turn 线程的 `ApprovalPutAlways` 或远端镜像可以改变
always 集合。此时 `AIndex` 指向的已不是 `LKey`——用户看到
`permissions: removed A`，实际删掉的是 B。

裁决结果不受影响（删的仍是「当时第 N 条」），但**回执是错的**。

**修法**：新增 `ApprovalStoreClearAlwaysAtNamed(Store, AIndex, out AOk,
out AKey)`，在同一次调用内取名 + 删除；bridge 改用它。整链透传
（protocol → ops → cluster → ports → bridge）。

### 发现 2（防御性加固，**非**已复现 bug）
`TAgentServer.HandlePermissionAlwaysClear` 在 `LRt = nil` 时跳过整个
分支，`LOk` 从未赋值（`out` 参数在 FPC 不保证清零）→ `if not LOk`
读栈残值 → 可能返回 `{"removed":0}` 假成功。

**重要**：我最初把它写成「修复假成功 bug」。负向验证时把两个
`Exit` 删掉恢复旧代码，测试**仍然绿**——说明该分支实际不可达：
`Ent` 必须由 `session/create` 装配，装配后 `Rt` 恒非 nil；而
`sessionId` 不存在时在分发前就被拦掉（返回 `-32602`，根本进不到
handler）。

所以：
- 代码改动保留（防将来会话表结构/生命周期变化，以及测试夹具手工
  塞 `Ent` 时静默出错）
- **注释与文档如实标为「防御性守卫」**，不写成修复现场 bug
- 新增的两条 server 断言（幂等列）是**契约测试**，不是回归测试

### 发现 3（死代码）
`ApprovalStoreMirrorAlways` 里 R-B48 之后 `LKept` 只增不用。删除。

## 为什么这轮值得做
三条发现里只有一条是真缺陷。如果我把它当「修了三个 bug」报上去，
就是虚假陈述；如果我不做负向验证，就永远不会知道「防御性加固」与
「真 bug」的区别。

**这也说明我前面几轮的负向验证方法是对的**：它当场抓住了
「测试没覆盖到目标分支」。

## 四家对照（实现不 `uses` 对照仓）
- **codex / opencode / grok-build / deepseek-harness**：删除类 API 都在
  同一次调用里返回「实际删掉了什么」，不让调用方分两步读-删。
结论：读-删分离本身就是接口设计缺陷，与并发无关也该消除。

## 改动文件
- `src/code888.protocol.types.pas` / `protocol.pas`：
  `ApprovalStoreClearAlwaysAtNamed`；删 `LKept` 死代码
- `src/code888.runtime.ops.pas` / `cluster.pas` / `ports.pas`：透传
- `src/code888.tui.runtimeport.pas`：bridge 改用 Named 版
- `src/code888.server.agent.pas`：两个 handler 的 nil-session 防御分支
  + 注释标为「防御」
- `tests/protocol/test_protocol.lpr`：`clear-at named`（三态）与
  `named no window`（位移后仍返回真实键名）
- `tests/server/test_agent.lpr`：nil-session 两条契约断言

## 门测
- `test_protocol` **88/0**（+2：named 三态、位移不漏报）
- `test_agent` 151/0（+2 断言）
- `test_tui_session` 254/0、`test_permission` 130/0、`test_tools` 395/0、
  `test_layout` 15/0、`test_loop` 138/0、`test_phase1` 241/0
- `check-modules` / `docs-check` PASS、GEN **3952**
- 负向验证与结论：
  - server 两个 `Exit` 删掉 → 测试**仍绿** ⇒ 分支不可达 ⇒ 定性为防御
  - `named no window` 的构造先写错过一次（插入位置算错，下标没位移）→
    测试红，暴露我的构造错误，改正后绿

## 观察项
- 「不可达的防御分支」要不要写，属判断：我选择保留并标注，因为它
  防止的是未来变更与手工夹具的静默错误；但**不为它写「已修复」**。
- `ApprovalStoreClearAlwaysAtNamed` 在 `AIndex=0` 时 `AKey=''`（全清
  没有单一键名），调用方需按 `AIndex` 分支处理文案。
- 后续若引入「批量按名字删除」，应复用 Named 的原子模式。

## 纪律
不自欺：区分「真缺陷」与「防御性加固」；负向验证必做且要求
**干净红**（非 AV、非恒真）；测试写错时先怀疑测试构造；
`v0.1.0` tag 不动。
