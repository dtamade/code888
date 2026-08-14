# M12 S12 server 多客户端并发 — 设计

> 依据 reference-codebases §3.5（Headless/LSP/RPC）。本刀把 S11 的「单连接串行」升格为「多客户端并发连同一进程」（CONTRACT §3.1 daemon 契约必选）。

## 1. 问题界定

- **现状**：S11 `RunAgentDaemon` = `while True do begin Conn := Accept; ServeAgentConnection(Conn) end` —— **串行**，同一时刻只服务一个连接。第二个客户端连接必须等第一个断开。
- **契约要求**：daemon **允许多客户端连同一进程**（CONTRACT §3.1）；session 池多 session 按 sessionId 路由（§3.2）。
- **不变量**：
  1. 每个连接独立服务，互不阻塞（连接 A 慢/断开不影响 B）
  2. 每连接事件只回本连接（S4 事件推送不串扰）
  3. 跨连接同 sessionId：由 home 磁盘持久化共享；内存 session 池每连接隔离（D24 一进程多 Session 池）
  4. 不引入锁竞争热点；保持 Pascal 可维护性

## 2. 三仓对照

| | codex（app-server / exec-server） | opencode（v2 server） | grok-build（leader IPC） |
|--|----------------------------------|----------------------|--------------------------|
| 并发模型 | actor 单事件循环 + channel + 每连接读写 task（tokio）；exec 每连接 run_connection + SessionRegistry 互斥占用 | Node 事件循环 + Effect fiber；按 sessionID 串行、跨 key 并发（RunCoordinator） | 单事件循环 + 每连接 handler task（全无锁结构化并发）；每 session 一个 OS 线程 |
| 消息路由 | ConnectionId 全局自增 + ConnectionRequestId 二元组；请求 id 重写命名空间 | URL sessionID → DB 查 location → 注入服务图；事件全局广播 + location 过滤 | 请求 id 重写 `{client_id}\|{id}`；session 订阅集合 + driver 独占 |
| 共享状态 | 共享只读 Arc；按资源串行化队列（Exclusive/SharedRead） | SQLite 事务 + durable event + seq（状态与连接解耦） | 主循环单写多读，无锁 |
| 断连处理 | RPC gate 收口 + 异步清理；exec 会话 TTL + 恢复 | 连接只是载体，状态在 DB+总线，断开不丢 | driver 转移 + live 缓冲 + 交互 replay |
| 实现底座 | Rust tokio async | TypeScript Effect 结构化并发 | Rust tokio async |

**code888 选择**：

- **并发模型**：**thread-per-connection（线程池任务）**。三仓都是「单事件循环 + 每连接 task」——那是 async/事件驱动的产物。code888 是 Pascal + 同步 nextpas.core，无 async/await 栈；`nextpas.core.thread` 提供线程池（`CreateThreadPool` + `Submit`），每连接 Submit 一个 `ServeConnTask` 即得「每连接独立执行流」，天然阻塞隔离。**借**三仓「每连接独立任务」的隔离思想；**拒**单事件循环（Pascal 无事件循环底座，thread-per-connection 更直接且连接数（编辑器 LSP 客户端级）远小于线程池瓶颈）。
- **每线程连接隔离**：S11 的 `GDaemonConn`（连接句柄）/`GAgentNotifier`（通知器）全局 `var` 在并发下会串扰。改 **FPC `threadvar`**（每线程存储）——每 worker 线程持有自己的连接句柄 + 通知器实例，天然消除串扰。**借** codex/grok 的「每连接独立状态」；这是 code888 相对三仓的**更简实现**（三仓用 HashMap<ConnectionId,...>，Pascal 用 threadvar 免查表）。
- **请求路由**：**不引入连接级 id 命名空间**。每个连接是独立的 `RunJsonRpcLoop`（独立线程），请求/响应天然按连接隔离；id 冲突只在连接内（S1 decode 已处理）。**拒** grok 的 `client_id|id` 重写（多连接共享一个 agent 才需要；code888 每连接独立 TAgentServer，无跨连接消息转发）。**拒** codex 的 ConnectionRequestId 二元组（同上）。
- **会话并发**：**每连接独立 TAgentServer（内存池）+ home 磁盘共享**。跨连接同 sessionId 并发写由文件系统层面隔离——**本刀不实现 driver 独占/互斥**（codex exec attach 互斥 / grok driver），留 S13（若产品需要）。本刀保证：不同 sessionId 完全并行；同 sessionId 由磁盘持久化 + 幂等 create（S11 已证）兜底，不崩不丢。
- **断连**：保持 S11 的 `ENetworkError` 静默结束 + 线程任务返回（每连接线程退出）。**借** codex「断连收口」思想，但无需 gate（连接关闭 → 本线程 loop EOF → 任务结束，天然收口）。
- **worker 数与背压**：daemon 用 `CreateThreadPool(0)`（core 默认 worker 数，通常 = CPU 核）；**拒** opencode 的 dropping queue + 背压（Pascal 无等价，编辑器连接量级无需）。连接数超过 worker 数时排队（线程池 FIFO），可接受。

**旗舰理由**：threadvar 每线程隔离是 Pascal 原生并发原语，比三仓的查表路由更少代码、更少出错面；每连接独立 TAgentServer 使多客户端 = 多单线程服务器，复用 S1-S11 全部已验证语义，扩展面最小。

## 3. 设计

### 3.1 并发模型

```
RunAgentDaemon(AHome, AAddr, APort):
  L := TcpListen(AAddr, APort)
  Pool := CreateThreadPool(0)          // core 默认 worker（≈CPU 核）
  while True:
    Conn := L.Accept                   // 阻塞 accept（线程池外的 accept 循环？）
    Pool.Submit(ServeConnTask(Conn))   // 每连接一个任务
```

**关键：accept 循环在哪个线程**？S11 accept 在主调用线程（阻塞）。多连接下 accept 循环需持续运行——它在 daemon 主线程（`RunAgentDaemon` 调用者），每 accept 一个连接就 Submit 到池。Accept 阻塞不会阻塞已 Submit 的连接（它们在自己的 worker 线程）。

### 3.2 threadvar 每线程隔离

```pascal
// daemon.pas
threadvar
  GDaemonConn: ITcpStream;     // 原全局 var → threadvar：每 worker 线程独立

function ConnRead(...): ... begin Result := GDaemonConn.Read(...) end;
function ConnWrite(...): ... begin Result := GDaemonConn.Write(...) end;

procedure ServeConnTask(const AConn: ITcpStream; const AHome: string);
begin
  GDaemonConn := AConn;                 // 本线程的连接句柄
  ServeAgentConnection(AConn, AHome);   // loop 内 ConnRead/Write 读本线程 threadvar
end;
```

`GAgentNotifier` 同理：`threadvar GAgentNotifier: TAgentServer` —— 每个 worker 线程独立通知器实例，S4 的「处理中实例即通知器」语义自动每线程成立。

**threadvar 陷阱**：线程池 worker 线程被复用 → 上次任务的 threadvar 残留。任务入口必须重置（`GDaemonConn := AConn` 天然覆盖；`GAgentNotifier` 由 TAgentServer.Create/Destroy 接管/释放，S4 已处理）。测试须覆盖「池复用同一 worker 跑两个连接」场景。

### 3.3 ServeAgentConnection 签名调整

S11 `ServeAgentConnection(AConn, AHome)` 在任务里设 GDaemonConn。S12 保持签名不变，但调用点改为线程池任务：

```pascal
procedure ServeAgentConnection(const AConn: ITcpStream; const AHome: string);
// GDaemonConn := AConn（threadvar）；Create TAgentServer；RunJsonRpcLoop；except ENetworkError；finally Free + GDaemonConn := nil
```

`RunAgentDaemon` 不再直接串行调用，而是 accept + submit：

```pascal
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16);
var
  L: ITcpListener;
  Pool: IThreadPool;
begin
  L := TcpListen(AAddr, APort);
  Pool := ThreadPool(0);
  try
    while True do
      Pool.Submit(@ServeAgentConnection, L.Accept, AHome);  // 语法待定：Submit 是否支持多参
  finally
    L.Close;
  end;
end;
```

**注意**：`Pool.Submit` 接受 `TThreadTask`（`reference to procedure`）——多参需闭包或封装。看 core 是否提供 `SubmitDirect(AData, AProc)`（有！`SubmitDirect(AData: Pointer; AProc: TThreadProc)`）→ 用 record 封装连接+home，SubmitDirect。或 Submit 闭包捕获。

### 3.4 测试策略（RED）

test_daemon.lpr 增补多连接并发门测：

1. **并发 create**：线程池里同时两个连接各自 create 不同 session（d-1/d-2），各自收到自己的响应（事件不回串）——验证 threadvar 隔离
2. **慢连接不阻塞**：连接 A 发一个请求不读响应（占住），连接 B 正常 create/turn——验证并发
3. **池复用 worker**：两个顺序连接（复用同一 worker 线程）各自正常——验证 threadvar 重置
4. 保持 S11 的三个测试通过（回归）

## 4. 拒绝清单

- **拒** opencode durable event + SQLite：code888 无 DB 依赖，home 磁盘 events.jsonl 已足够
- **拒** codex actor 单事件循环：Pascal 无 tokio/async，线程池更直接
- **拒** grok 请求 id 重写：每连接独立 loop，无跨连接转发
- **拒** session driver 独占/互斥（S13 待定）：本刀不同 sessionId 并发即满足契约，同 session 由幂等 create + 磁盘兜底

## 5. 与 core 边界

- `nextpas.core.thread` 线程池（Submit/SubmitDirect/WaitAll）
- `nextpas.core.net` TcpListen/Accept/ITcpStream
- threadvar 为 FPC 编译器内置，无 core 依赖
