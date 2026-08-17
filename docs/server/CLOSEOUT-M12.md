# M12 收口报告（server LSP/JSON-RPC——模块收口判定）

> **状态**：进程存档（模块收口工作流记录，非权威）。已落地状态以 ROADMAP.md §1.3/§8 为准；运行契约见 **CONTRACT.md**、时序与不变量见 **ARCHITECTURE.md**。
> **收口总评**：必达面全闭（传输/方法/鉴权/订阅/控制面/schema/工具面）；三仓对照逐条实证（reference-codebases §3.9、§3.13 裁定）；零 FPC RTL 违规、零 core 绕过；装配一致性五维度与 cli/TUI 同源（M13 装配一致性收口判定，[`../plans/m13-assembly-closure.md`](../plans/m13-assembly-closure.md)）。

---

## 1. 结论摘要

| 面 | 契约要求 | 落地 | 门测锚点 |
|----|----------|------|----------|
| **传输** | stdio 必达 + daemon 多客户端 + UDS 控制面 | `server lsp --stdio` / `server daemon [--addr --port]` / `--uds` | test_transport 7 / test_daemon 9 |
| **方法面** | initialize/shutdown/exit + `code888/*` 扩展（session 池路由） | `TAgentServer` + `RunJsonRpcLoop`；`code888/session/create|load 占位|turn/run|cancel|state/get|documents|event/*|control/*` | test_agent 37 |
| **鉴权** | 运行期总有 token、未鉴权拒、常量时间比较 | `code888.server.auth`：env → `server.auth`（0600 越权拒启）→ 首启生成 32B hex；-32001 | test_agent auth 用例（S15） |
| **订阅** | per-connection 白名单过滤，向后兼容 | `initialize code888_events` 声明 + `subscribe`/`unsubscribe`；`FSubMut` 专用递归锁 | test_agent 订阅用例（S15） |
| **控制面** | 优雅关停、非阻塞可达 | `code888/control/ping|status|shutdown`；非阻塞 `TryAccept` + `IEvent.WaitTimeout(50ms)` 节拍 + `GPool.Shutdown` | test_daemon uds control（S15）；e2e shutdown 退出码 0 |
| **schema** | 静态导出 | `code888.server.schema` 静态 JsonBuilder + cli `server schema [--out]`（退出码 0，刀 14 修复） | test_agent schema（S15）；test_phase1 退出码 |
| **工具面** | S5 默认关；开 → 工具 + 档位同源权限 | cli `--tools` 透传三入口（刀 13）；`ApplyEntryTools` 装配（刀 9 档位/刀 12 config 全键/刀 14 逻辑根） | test_agent S5 用例 / e2e warning 矩阵 |

## 2. 收口台账（S1–S15 → 后置刀 → 装配补刀）

### 2.1 S1–S15（2026-08-05 ~ 08-06，逐条落地）

| 切片 | 内容 | 门测锚点 |
|------|------|----------|
| S1 | JSON-RPC 2.0 消息层：四类消息 + LSP Content-Length 帧（增量 feed、坏头/非数字/超长 → fatal、8 MiB 防御）+ 严格校验 -32600 | test_rpc 9 |
| S2 | stdio 传输 + 消息循环：`TJsonRpcIo`（ReadFn/WriteFn 注入）+ `RunJsonRpcLoop`（decode 失败 -32700、handler 无响应兜底 -32601、坏帧/EOF 终止、跨帧缓冲）；cli `server lsp --stdio` | test_transport 7 |
| S3 | session 池 + 方法翻译：`TAgentServer` 每 session 独立 TRuntime、`CreateOrGet`（对齐 D23 -s）；create/turn/run/state/get | test_agent 8 |
| S4 | 事件推送：`AWriteFn`（nil=不推送）+ `EmitEvent`；每 entry `THookRegistry`（6 类型）；`session_start` 先于 create 响应、`session_end` 随退出 | test_agent 10 |
| S5 | 工具装配：`SetToolsEnabled`（默认关；开 → `RegisterPhase3Tools` + `SetTools(ListToolSpecs)` + 档位权限）+ `SetProviderOverride`（nil=fake 兜底）+ `DefaultServerConfirm`（只读自动放行） | test_agent 12 |
| S6 | `turn/cancel` + state 字段：共享校验区、`Rt.Cancel` 幂等、`state` 回显 | test_agent 15 |
| S7 | LSP textDocument 文档注册表：didOpen/didChange（contentChanges 末项全量替换）/didClose；capabilities 声明 textDocumentSync | test_agent 19 |
| S8 | 文档注入 turn：`files:[uri]` 组装 `<file>` 块、响应 `injected` 计数 | test_agent 22 |
| S9 | files 磁盘回退：未打开文档 file:// 前缀校验（session root 内）+ JSON 转义还原 | test_agent 25 |
| S10 | 注入截断 + 总预算：单文件 32 KB 截断、次 turn 128 KB 总预算 | test_agent 27 |
| S11 | TCP daemon：`RunAgentDaemon`（TcpListen → Accept 循环 → 服务 → 关闭）；会话经 home 持久化跨连接共享 | test_daemon 30 |
| S12 | 多客户端并发：`GDaemonConn`/`GAgentNotifier` 改 **threadvar** 每线程隔离；每连接池任务（record 堆分配防循环覆盖） | test_daemon 33 |
| S13 | 同 session 跨连接串行：`code888.server.gate` per-session 排号 ticket 门闩（严格 FIFO、无 owner、condvar 零空转 ~100ns）+ turn 锁内 reload 判定 | test_agent 28 / test_daemon 7 |
| S14 | 非阻塞控制面：读写分离（出站队列 + writer 线程 + 异步 turn/run）+ `turn/cancel` 立即打断 + `RequestCancel`/`CancelPending` | test_agent 29 |
| S15（后置刀四件，2026-08-15） | ① daemon 鉴权（`code888.server.auth` + `code888/auth` 常量时间比较）② 事件订阅（per-connection 白名单 + `FSubMut` 专用递归锁——hook 回调在 `FTableMut` 持锁上下文触发，共表锁 = 重入死锁，mutation 实测红）③ UDS 控制面（core `UnixListen` 反哺：bind 前 unlink + 0600；`control/ping|status|shutdown`；非阻塞停机——阻塞 accept 无法被 close 唤醒，gdb 实测）④ schema（静态 JsonBuilder + cli `server schema`） | test_agent 35 / test_daemon 9 |

### 2.2 装配一致性补刀（2026-08-17，M13 主题，详见 m13-assembly-closure.md）

| 刀 | 内容 |
|----|------|
| 刀 9 | server.agent 档位注入：`ACfg` 构造参（不 owns）+ `PermissionProfile` getter + 权限上下文与 cli/TUI 同源（`PermissionProfileFromConfig` → `BuildDefaultPermissionContext`）；daemon 透传链 6 参；cli `WarnTrustedServerProfile`；test_agent 35→36 |
| 刀 12 | server config 全键 `ApplyConfig`：BindEntry 装配点（BindSession 后、工具装配前，对齐 TUI）；`max_rounds=1` + 永远 tool_use provider → CallCount=3；test_agent 36→37 |
| 刀 13 | M12 S5 工具面从 cli 暴露：`--tools` 旗标透传（stdio + daemon 六层链 `RunAgentDaemon[Uds] → ServeAcceptLoop → TConnArgs → ServeConnDirect → ServeAgentConnection → TAgentServer.Create`）；warning 语义修正为工具装配时才打 |
| 刀 14 | 两处真实缺陷：① `RunCli` case 尾部 `Result := 1` 兜底覆盖 daemon/schema 的 `Result := 0` → `Exit(0)`（**daemon shutdown 优雅关停与 schema 正常生成退出码 0**）② server 无 `SetLogicalRoot` 调用点 → BindEntry 补逻辑根装配（session root 非空才设；canonical 防护随附）；e2e 冒烟沉淀 `scripts/check_server_e2e.py` |

## 3. 三仓对照结论（索引 reference-codebases）

| 主题 | 借鉴 | 拒绝/修正 | code888 自定 |
|------|------|-----------|-------------|
| 鉴权（§3.9） | codex 本机文件权限即认证 + 常量时间比较；opencode env 密码模式（实证核验无自动生成/落盘） | codex「非回环拒绝」→ 因首启自动生成 token 永非空，改非回环放行 + 提示 token 位置 | env → `server.auth` 0600 → 首启 32B hex（codex 无自动生成）；组/他位越权拒启 |
| 订阅（§3.13） | codex `initialize opt_out_notification_methods` | — | 白名单缺省全收（向后兼容）+ `FSubMut` 专用递归锁 |
| UDS/控制面（§3.9） | grok-build UDS 文件权限控制面 | grok 字节代理桥（无反向请求通道，不必要） | 非阻塞 `TryAccept` + `IEvent.WaitTimeout(50ms)` 停机（阻塞 accept 无法被 close 唤醒，实测） + `GPool.Shutdown` 优雅关停 |
| 并发（S13/S14，§3.13 裁定） | — | codex exec-server 拒绝式（-32010+30s TTL，无重试恢复语义）、opencode join 合并（请求-响应无「合并 drain」语义）、grok leader 软独占（无反向请求通道）——**三家全拒** | per-session ticket 门闩（FIFO 无 owner ~100ns）+ 读写分离 writer 线程 + threadvar 每线程隔离 |

**超越点实证（§3.13 裁定）**：M12 S13 gate 门闩对照 **成立**（三家均实证）；M12 后置刀 订阅/UDS/停机 **成立**；独有点收敛为 **FSubMut 专用递归锁**、**非阻塞 TryAccept + 事件轮询停机**（与 workspace 编排层等并列 code888 真实独有点）。

## 4. 测试面

| 套件 | 用例 | 覆盖 |
|------|------|------|
| test_rpc | 9 | JSON-RPC 编解码 + 帧 + 严格校验 |
| test_transport | 7 | 传输/消息循环/坏帧/EOF/AStop |
| test_agent | 37 | 方法翻译/事件/工具装配/文档/注入/截断/鉴权/订阅/schema/config/档位 |
| test_daemon | 9 | TCP/UDS 并发/串行/池复用/慢连接/鉴权门/控制面 |
| test_phase1 | 90 | cli 层：`server lsp` 旗标、`server schema` 退出码（刀 14）、`--tools` 装配 |
| check-server-e2e | 7 项 | 进程级：warning 语义矩阵 ×3 + daemon UDS 完整握手（auth→initialize→create→turn→status→shutdown）+ 退出码 0 + 无 `--tools` 回归 |

全量：13 套件 / 33 测试文件门测全绿 + `make check-server-e2e` + `make smoke-tui`（28 轮）+ `make check-idle-cpu`（<0.1% 关闸）。

## 5. 遗留与挂账

**全部清零。** 诚实记录两点（非挂账，文档债/决策点）：

1. **`docs/server/README.md` 历史叙述未随实现演进**：§2.3 的 `server lsp --port --daemon`、§3.1 的 `StartLspServer(stdio)`、§3.3 建议布局 `code888.server.main.pas` 均为早期占位；实际入口为 `RunLspStdioServer` / `RunAgentDaemon[Uds]`（CONTRACT §6 为权威签名）。README 为阶段导航文档，涉及 M12 现状时以 CONTRACT/ARCHITECTURE 为准，未在收口刀内重写（最小改动原则）。
2. **CONTRACT §4.2 决策点**：`code888/session/load` **全量落地（刀 17 本体 2026-08-17 / 刀 18 fork 2026-08-17）**——按 id 严格 load、不存在则错（-32602）、幂等（仅限纯 load）、跨进程磁盘恢复；fork 决策点**已定案落定**：可选 `beforeMessageId` → 物理复制父历史到分支点（含）为新会话（新 id 自动生成，响应 `{id,parent}`，meta `parent_session_id` 溯源，父继续演进不影响子），分支点不存在 → -32602，fork 每次生成新分支（父在池内也 fork）。`code888/progress` 通知（可选）保持挂账——非必达面。

## 6. 作者结论

M12 模块收口判定**通过**：必达面全闭、对照结论实证、门测与 e2e 双面覆盖、装配一致性五维度与 cli/TUI 同源；挂账清零，无 NEXT。