# 长期机制第 38 轮（R-B46）：`clear <n>` 回执可判别

## 来源
R-B44 引入 `ApprovalStoreClearAlwaysAt` 时留了一条观察项：

> 越界返回 0，与「空表全清返回 0」不可区分。

R-B44 的缓解办法是 server 侧「先用 `ApprovalAlwaysKeys` 做只读越界
校验再删」，但两段之间仍有窗口，且 bridge 侧是拿键表猜——如果键表与
删除瞬间的表不同（并发 turn 写入/镜像），回执可能给出错误的
「没删掉」或错误的「删了」。

## 设计
新增 `ApprovalStoreClearAlwaysAtEx(Store, AIndex, out AOk): Integer`：

| 场景 | 返回 | AOk |
|---|---|---|
| `AIndex = 0`，表空或非空 | 删除条数 | **True**（clear all 幂等语义） |
| `AIndex = n`，命中 | 1 | **True** |
| `AIndex = n`，越界（含空表） | 0 | **False** |
| `AIndex < 0` | 0 | **False** |

`ApprovalStoreClearAlwaysAt` 保留为薄包装（丢掉 AOk），旧调用点零改。

消费点改为 Ex 版：
- `TRuntimeBridge.PermissionsClear`：越界时精确回 `no grant #n`，
  不再靠键表猜；`LKey` 只用于回执文案（可能为空，此时回执退化为
  通用失败文案，不会崩）。
- `TAgentServer.HandlePermissionAlwaysClear`：`not LOk` → `-32602
  'no such grant'`，删掉了原来的「只读预检」两段式，窗口归零。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：删除类操作返回 `Result<Removed, NotFound>`，错误可判别。
- **opencode**：permission 变更返回结构化结果，不靠返回值巧合。
- **grok-build**：permission 表操作返回显式错误枚举。
- **deepseek-harness**：approval 决策回执带 outcome 字段。
结论：「删了 0 条」与「目标不存在」必须可区分——否则 UI 只能说
含糊的「没删掉」，用户无法判断是自己点错还是真没有。

## 改动文件
- `src/code888.protocol.types.pas` / `protocol.pas`：`Ex` 版本 +
  旧版薄包装
- `src/code888.runtime.ops.pas` / `cluster.pas` / `ports.pas`：
  `ApprovalClearAlwaysAtEx` / `ClearApprovalAlwaysAtEx` 透传
- `src/code888.tui.runtimeport.pas`：bridge 用 Ex 判别
- `src/code888.server.agent.pas`：server 用 Ex 判别（删掉只读预检）
- `tests/protocol/test_protocol.lpr`：`approval store clear-at ex`

## 门测
- `test_protocol` **86/0**（+`clear-at ex`：空表 clear all 成功 0 条、
  空表 idx 1 越界、负数非法、命中 1 条、删后越界、非空 clear all 成功）
- `test_agent` 151/0、`test_tui_session` 254/0、`test_permission` 130/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_loop` 138/0、
  `test_phase1` 241/0
- `check-modules` / `docs-check` PASS、GEN **3950**
- **负向验证（两次）**：
  1. 删掉越界 guard → AV（越界访问），算红但不够干净
  2. 让越界时 `AOk := True`（谎报成功）→ 干净红
     `empty idx 1 is out of range`；还原绿
- `FULL=1 make check` 见提交前记录

## 观察项
- `LKey` 在并发窗口里可能取不到（键表与删除瞬间不同），此时单个删除
  成功的回执会退化为不含键名的版本。这是可接受的降级：不会误报失败，
  只是文案少一段。
- 若要彻底消除，可让 Ex 版同时 out 出被删的键名（下一个自然升级点）。

## 纪律
不放宽功能断言/阈值；负向验证必做（且要求「干净红」而非 AV）；
提交用显式文件列表；`v0.1.0` tag 不动。
