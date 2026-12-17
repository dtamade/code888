# task_plan — ACP 端到端验收（R66）

> 本文件是本轮的**执行计划单源**。研究结论写 `findings.md`，逐阶段流水写 `progress.md`。
> 路线图同步：`docs/plans/ROADMAP.md` 当前轮 / 最近 5 刀 / 下一刀。
> **状态：已完成（2026-12-17）**

## 目标

让 ACP（Agent Client Protocol）在**真实客户端场景**下被证明可用，而不是只有
`check-acp` 的 22 项内部断言。

判据（全部满足才算完成）：

1. 一个**独立进程**的模拟客户端，经 stdio 与 `code888 acp` 完成完整会话；
2. 覆盖 initialize → session/new → prompt（流式）→ 文件写盘 → session/load →
   错误帧 → 关闭；
3. 每条腿都有**可证伪断言**（不是「没崩就算过」）；
4. 负向对照至少一条（关掉被测行为必须变红）；
5. 门禁全绿，路线图与 CHANGELOG 同步。

## 当前已知（开工前勘察）

| 项 | 现状 |
|---|---|
| 实现 | `acp.protocol` 1338L / `acp.host` 713L / `acp.replay` 418L / `acp.toolresult` 162L |
| 内部门 | `check-acp` **22 项全绿**（含 initialize/new/stream/permission/load/cancel/…） |
| 测试 | `tests/server/test_acp.lpr`（进程内） |
| e2e | **无独立 ACP 客户端脚本**；`accept-real-chain` 走的是 `analyze --local`，不是 ACP |

**缺口**：所有 ACP 验证都在**同一个进程内**（`test_acp` 直接调协议层）。
真实用法是「编辑器进程 ↔ 子进程 stdio」，跨进程边界上的帧读写、背压、
EOF、信号都未被覆盖。

## 阶段

### Phase 1 — 勘察与计划（complete）

- [x] 读 ACP 实现与既有门测
- [x] 确认缺口：无独立进程 e2e
- [x] 确认最小握手序列（从 `acp.protocol` 读出：newline-delimited JSON-RPC 2.0，
      `initialize` / `session/new` / `session/prompt` / `session/load` /
      `session/close`，`session/update` 为服务端推送）
- [x] 产出 `findings.md` R66 首节

### Phase 2 — 独立 ACP 客户端骨架（complete）

- [x] 新增 `e2e/acp_client.py`：spawn `code888 acp`，JSON-RPC over stdio
- [x] send/recv 带超时与帧校验（超时抛 `TimeoutError`，不无限等待）
- [x] 冒烟：initialize 往返成功，`protocolVersion=1`、`agentInfo.name=code888`

### Phase 3 — 完整会话链（complete）

- [x] session/new → 拿到 sessionId（`acp-<uuid>`）
- [x] session/prompt → 收到 `session/update` 流式 delta 与 `result.stopReason=end_turn`
- [x] 会话落盘：`events.jsonl` 存在且行数 > 0
- [x] session/load 恢复同一 sessionId
- [x] 未知方法返回 `-32601` 错误（不是挂起、不是崩）
- [x] EOF 后进程退出码 0

### Phase 4 — 负向对照（complete）

- [x] 二进制不存在 → **rc=91**（不静默通过）
- [x] 假二进制挂起 → **rc=1**（超时被捕获，不无限等待）
- [x] 未知方法 → 明确 JSON-RPC 错误码

### Phase 5 — 收口（complete）

- [x] `make check-acp` 仍绿（22 项）
- [x] 新 e2e 接入 `accept-0.3.0.sh`（`acp-e2e: PASS`）
- [x] 路线图 / CHANGELOG / findings / progress / 本文件同步

## 错误记录

| 错误 | 尝试次数 | 解决 |
|---|---|---|
| `sed` 从 `2>&1` 的混合输出里取 fork id 失败 | 1 | 分离 stdout/stderr 重定向 |
| `check_server_security.py` 用相对路径 `./build/bin/code888` 在 worktree 下找不到 | 1 | 改传 `$PWD/build/bin/code888`（主树本就通过，属调用约定） |
| `accept-0.3.0.sh` 里用 `{ ... }` 写多行注释导致 shell 解析错误 | 2 | 改 `#` 行注释（同一错误在本轮出现两次，已记住） |

## 决策记录

| 决策 | 理由 |
|---|---|
| 用 Python 写客户端而非 Pascal | e2e 要模拟**外部编辑器**，用与实现不同的语言才能证明协议边界真的可互操作；同语言容易共享假设 |
| 复用 replay provider 而非真模型 | 确定性；真模型留给 `check-real-llm-wire`（已有） |
| 工具调用腿未单独断言 | 本 e2e 用 replay 的纯文本 delta；工具+审批的跨进程腿由 `check_real_llm_wire`（HTTP+SSE+tool_calls+真实写盘）覆盖。**如实记录为未覆盖项**，见 findings |

## 未覆盖（如实）

~~工具调用 + 审批的 ACP 跨进程腿~~ → **R67 已补**（见下）。

## R67 补充 — 工具调用跨进程腿（complete）

- [x] 批准腿：replay 夹具产生 WriteFile → ACP 真的执行 → 文件内容精确匹配
- [x] 信任档契约：workspace 档**不弹审批**（契约 §4.7 信任免除），断言钉住该行为
- [x] 拒绝腿：read-only 档 → 零写盘（fail-closed）
- [x] 负向：文件不存在时必须为假（拒绝腿真能红）

**发现的架构事实（非缺陷）**：`workspace`/`full-access` 档按契约
（`PLAN-realuse-round13 §4.7`）`Trusted=true`，工具 capability 确认门被信任
免除。我一度把它当成安全缺口去改 `WriteCap.NeedsConfirm`，`test_tools`
422/0/0 虽仍绿，但**它违背契约**，已回退。ACP 默认档就是 workspace，
所以「写盘不弹审批」是**正确行为**，e2e 现在钉住它而不是假设相反。
