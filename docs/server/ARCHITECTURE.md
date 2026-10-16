# server ARCHITECTURE.md

> code888/server — LSP / JSON-RPC 服务器架构总览（Phase 0）

## 1. 模块位置

```
用户 (VSCode 插件 / IDE 扩展 / 脚本)
    ↓ argv（经 cli）或已有进程
Surfaces
    ├─ cli   ──DispatchServerLsp──┐
    ├─ tui                        │
    └─ server (LSP / JSON-RPC) ←──┘  本模块
           ↓ ServerCommand
Runtime  (agent 状态机)
           ↓
Session · Hooks · Tools · Workspace · Provider · Config
           ↓
Protocol (Message / Part / Event / …)
           ↓
nextpas.core.* (json, process, http, …)
```

server 位于五平面**第 1 层（Surfaces）**，是编辑器集成的专用表面：

- **上层**：cli 解析 `server lsp [--stdio|--port|--daemon]` 后调用 `StartLspServer`
- **下层**：只通过 runtime 消费 agent 能力；类型语义对齐 protocol
- **横向**：与 tui 并列，不互相依赖；不直达 workspace/git

**核心原则**：只翻译请求为 runtime 可消费的命令与回推事件，**不执行** agent 语义、不操作 git、不持有会话真相源。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 生命周期 | 启动传输、握手、请求循环、`shutdown`/`exit` 有序关闭 |
| 协议编解码 | JSON-RPC 2.0 帧读写；LSP method 路由 |
| 命令翻译 | 外部请求 → `ServerCommand{method, params}` → runtime |
| 事件推送 | runtime/session 事实 → `ServerEvent` → 客户端 notification |
| 传输选择 | stdio（单连接）与 socket/daemon（可多客户端） |
| 错误映射 | 内部失败 → JSON-RPC error code / message，不泄漏内部堆栈为契约 |

**禁止**：

- 在 server 内推进 agent 业务状态机细节（由 runtime 独占）
- 直接 chdir、libgit2、工具执行、Budget 扣减
- 把 session 可变状态缓存在 server 作为真相源
- 跳过 runtime 向 workspace 发 `WorkspaceCommand`

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致；此处说明架构角色。

```pascal
type ServerCommand = record
  method : string      // LSP / 扩展 method 名
  params : JSONValue   // 原始参数；handler 再解析
end;

type ServerEvent = record
  notification : string  // 推送方法名
  params       : JSONValue
end;

// 唯一公开过程入口
function StartLspServer(stdio: boolean): void;
```

### 3.1 类型角色

| 类型 / 入口 | 架构角色 | 主要交互方 |
|-------------|----------|------------|
| `ServerCommand` | 入站请求的统一包装 | server → runtime |
| `ServerEvent` | 出站通知的统一包装 | runtime/session → server → 客户端 |
| `StartLspServer` | 阻塞服务主循环 | cli / 进程入口 |
| `JSONValue` | 与具体 agent 类型解耦的载荷容器 | protocol JSON 表示 / core |

### 3.2 传输相关（实现侧，非 CONTRACT 强制字段）

| 概念 | 说明 |
|------|------|
| stdio 传输 | 读写 stdin/stdout；与扩展宿主进程同生共死 |
| socket 传输 | 绑定端口接受连接；daemon 可 fork/detach（Phase 3） |
| 会话映射 | 可选：connection id → runtime 句柄；**不得**复制 session 消息轨为第二真相 |

### 3.3 Superset 行数据流（2026-08-31，S16）

> `server` 富化列表 `TSupersetRow`：`session` 计数源 `SessionChildSummary` + `superset.BuildSupersetRow` 纯函数，`agent` 透传，`daemon` 落 JSON。

```text
events.jsonl(首条 user + FoldStreamDeltas)
  → code888.session.SessionChildSummary → TChildSummary{assistantLines,toolCount,failedCount,tokenSummary=FormatTokensCompact}
  → code888.server.superset.BuildSupersetRow(80ch Utf8Truncate, lastActiveAt, workspaceKey, status)
  → TAgentServer.HandleControlStatus / HandleStateGet(列表分支) → sessions: TSupersetRow[]
  → SupersetRowToJson → TJsonRpcIo → 客户端（TUI 按“用户消息为父、响应四归类为子”树渲染）
```

- 单游标分页（另刀未实现，现状硬 64 钳位，见 CONTRACT 分页节）：形状预留 `?cursor=base64(lastActiveAt+id)&limit=64`（`CODE888_SERVER_LIST_LIMIT=64`，`Reverse(lastActiveAt), id`），`merge_and_paginate` 按 `boundary` 截断；缺失回退 `DisplayTitle=id`。
- 底座唯一 `nextpas.core.json` 序列化 + `nextpas.core.text.utf8.Utf8Truncate`；不新增线程（`RunAgentDaemon*` 复用 Accept 循环）。

## 4. 数据流

```mermaid
flowchart TD
    EXT[VSCode / LSP 客户端] -->|JSON-RPC Request| TR[Transport stdio/socket]
    TR --> RPC[JSON-RPC 编解码]
    RPC --> RTG[Method 路由]
    RTG --> CMD[ServerCommand]
    CMD --> RUN[runtime]
    RUN --> SES[session / tools / workspace]
    SES --> EV[事实 Event / Snapshot]
    EV --> SEV[ServerEvent]
    SEV --> RPC
    RPC --> TR
    TR -->|Notification / Response| EXT

    subgraph server 模块边界
        TR
        RPC
        RTG
        CMD
        SEV
    end
```

> Superset 行（2026-08-31 S16）：`SES -- FoldStreamDeltas/FormatTokensCompact --> SessionChildSummary -- BuildSupersetRow(80ch) --> TSupersetRow -- SupersetRowToJson --> SEV`，`control/status` 与 `state/get` 列表分支同行，单游标 `base64(lastActiveAt+id)` 分页（另刀未实现，现状硬 64 钳位）。

并发视图（M12 S11–S14）：每连接读循环不阻塞，turn 异步池任务，跨连接共享 gate/sink：

```mermaid
flowchart LR
    subgraph CONN1["连接 1（处理线程）"]
        RL1["读循环"]
        AG1["TAgentServer"]
    end
    subgraph CONN2["连接 2（处理线程）"]
        RL2["读循环"]
        AG2["TAgentServer"]
    end
    POOL["池任务线程（IThreadPool）"]
    GATE["TSessionGateTable（per-session 门闩）"]
    SINK["每连接出站队列（IConnSink）"]
    WR1["writer 线程"]
    WR2["writer 线程"]

    RL1 --> AG1
    RL2 --> AG2
    AG1 -->|"turn/run"| POOL
    AG2 -->|"turn/run"| POOL
    POOL -->|"同 session 串行"| GATE
    AG1 -->|"事件/响应"| SINK
    AG2 -->|"事件/响应"| SINK
    SINK --> WR1 -->|socket| CL1["客户端 1"]
    SINK --> WR2 -->|socket| CL2["客户端 2"]
    AG1 -->|"create/turn/state 过 gate；cancel 不过 gate（立即打断）"| GATE

    style POOL fill:#e8f0e8
    style GATE fill:#e8e8f0
    style SINK fill:#f0e8e8
```

> 收尾序列（B11 有界排空 + 强制关闭）：`Sink.Close`（停新帧）→ `Done.WaitTimeout(CODE888_SERVER_WRITER_DRAIN_MS=5000)`（健康连接毫秒级排空，响应帧完整送达）→ 超时才 `Conn.Shutdown` + `Close`（卡在 Write 的 writer 立即失败退出，半开对端不再拖住 Done）→ 再等一轮（仍超时则放弃，任务照常返回）。中止前置会丢弃排空中的响应帧（门测实证红），故强制关闭只能是第二步。writer 写失败一律停写退出（旧代码逃逸线程异常）。三仓同形：codex 断半 abort / opencode 关闭限时 / grok 宽限排空后强制关。门测 `stuck writer teardown bounded (B11)`（fake 卡死 socket + 直驱真 writer，5s 级）。

> 出站 relay 交界（M14-L5-①，H-series 接线，不复制语义）：出站只有 `server.relay.link` 单常驻线程 + 看守（Connect→Read/Ping→Backoff，单线程半双工 + 看守 5s 切片查到期即 Cancel 建连 token + Abort 当前传输：core 无并发 R/W 锁、无读超时 surface、无 Pong 可见性，W0b 结论）；只经 `ConnectWebSocket` facade，禁 `http.impl.*` 直链；纯面 `server.relay`（票据窗/退避/复位/liveness 驱逐/重连等待/shed 单源/拨号头/cursor 头/首帧 verdict/可重放分类/转发准入/128 有界 outbox（载荷原文 8MB 封顶 + 回补）/32 未 ack 窗）+ `relay.stats` 64 键表 + `relay.audit` 256 环（双生产者：link 记握手/重连，agent 记本地去重；锁序 LinkMu 外层→StatsMu/AuditMu 内层；共享 outbox/未 ack 窗在 LinkMu 内）；传输落定与启动门见 link 纯面；帧级路由在门测桩，产品 link 转发默认关（`hub.enabled=false` 即保活；开后满则 `tenant-relay` shed）。权威语义见 `CONTRACT.md §9.4`，门测见 `test_http`（权威计数见 `docs/server/tests/focused-gate.md` §口径注记，现行 92 注册（`T.Test` 行数；2026-10-15 实跑 86 通过 + 6 门控跳过，见 round-58-verify.log；89=83+6 为 R-T1 后时点快照；实测以 `make test-server` 为准），hub 规约见 `codeServer888.md §13`。

### 4.6 传输门面最佳形态（X8-T2，docs-only 设计冻结，2026-10-14）

> QUIC-ready 不 QUIC-first：本轮零 src 新建，`code888.transport` 抽取待 ≥2 处重复装配实证后另刀（YAGNI）。

- `TRouteSlot`：`BuildClient(url,routeClass)/Get(url)` + 重定向逐跳重选 + 跨 origin 脱敏（借 codex 路由池）。
- `TSharedH2` 常驻 + `TNoPoolH1` 逃生 + 环境旋钮/kill-switch；构建失败不缓存（借 grok 共享 H2+逃生）。
- `THubMux(url,principal)` 一线多会话，先包 WSS 再换底，禁每消息建线程（借 grok Hub 复用）。
- `TQuicSlot` 接口位：core 出 QUIC facade 即插，bridge §4.2 五件齐才重入。
- 拒绝真 QUIC 依赖（三年协议不付今天账）；拒绝 Chromium 共享池直用（长 SSE 污染普通池，物理隔离）。
- core 反哺候选登记见 bridge §6.10（传输面候选随 XQ 行同列）。

### 4.5 解码失败计数（F11，2026-09-28 冻结）

`ReactorRunFrame` 见 `DecodeJsonRpcMessage` 不通过即按帧记 `ReactorBenchStats.DecodeFail`（`TReactorBench` 快照口径，与 F2/BUF 同源）。冻结语义：成帧正确但 JSON-RPC 非法只计数，不断连接，无阈值无摘除。门测 `TestDecodeFailCounted`（`tests/server/test_daemon.lpr`，单连接 32 坏帧 + ping 屏障，同连接 FIFO 保证排空）。三仓对照见 `reference-codebases.md` §3.29。

### 4.1 启动与握手时序

```mermaid
sequenceDiagram
    participant CLI as cli
    participant SRV as server
    participant TR as Transport
    participant CLI2 as LSP 客户端
    participant RT as runtime

    CLI->>SRV: StartLspServer(stdio)
    SRV->>TR: OpenStdio 或 Listen(port)
    CLI2->>TR: initialize(params)
    TR->>SRV: ServerCommand{initialize}
    SRV-->>CLI2: InitializeResult（能力）
    CLI2->>TR: initialized
    Note over SRV: 进入就绪请求循环

    CLI2->>TR: 业务 method
    TR->>SRV: ServerCommand
    SRV->>RT: Submit / 映射调用
    RT-->>SRV: 结果或异步 Event
    SRV-->>CLI2: Response 或 ServerEvent 通知

    CLI2->>TR: shutdown
    SRV-->>CLI2: 确认
    CLI2->>TR: exit
    SRV->>TR: Close
```

### 4.2 一次业务请求的翻译路径

```mermaid
sequenceDiagram
    participant C as 客户端
    participant S as server
    participant R as runtime
    participant Sess as session

    C->>S: textDocument/* 或 code888/*
    S->>S: 校验 JSON-RPC 形状
    S->>S: method → ServerCommand
    S->>R: 投递命令（不本地执行 agent）
    R->>Sess: AppendMessage / GetState / …
    R-->>S: 完成或失败
    alt 同步响应
        S-->>C: JSON-RPC result / error
    else 异步进度
        S-->>C: ServerEvent notification
    end
```

### 4.3 stdio vs daemon 数据面差异

| 维度 | stdio | daemon / socket |
|------|-------|-----------------|
| 连接数 | 通常 1 | N |
| 生命周期 | 随扩展宿主 | 独立进程 |
| 多窗口 | 每窗口一进程 | 可共享 |
| 安全面 | 管道、本机 | 端口绑定、**鉴权必达**（契约条款，排期 M12 后置刀）：默认仅绑 127.0.0.1 + 可选 `CODE888_SERVER_PASSWORD` env 密码或首启 secret（0600 auth 文件）；未鉴权请求 → 错误码拒绝；UDS 文件权限方案（Phase 3+ 预留） |

### 4.4 通知订阅与退订（2026-08-14 对照登记）

> code888 **S12 事件路由不变量已领先**（「事件只回本连接」，无广播语义）；订阅面只加过滤表。

- **订阅 = initialize 时冻结的 per-connection 过滤表**：客户端在 initialize 携带订阅声明（sessionId 集合 / 事件类型集合）；未声明 = 只收本连接发起操作的直接回执（现状不变）。
- **退订**：`code888/event/unsubscribe`（或 initialize 快照 + 显式重订阅），改表即时生效、无需重建连接。
- 对照：grok/opencode 均以连接级订阅 + 过滤器实现；code888 不加全局事件总线（不改 S12）。

## 5. 邻模块交界

### 5.1 交界表

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `cli` | ← 被调用 | `StartLspServer(stdio)` | cli 解析后委托；不实现 LSP |
| `runtime` | → 调用 | `ServerCommand` 投递；`GetState`/`Cancel` 等映射 | **唯一** agent 语义入口 |
| `runtime` | ← 事件 | 进度 / 完成 / 失败 | 包装为 `ServerEvent` |
| `protocol` | → 类型对齐 | Message / Part / Event 语义 | server 不实现协议行为 |
| `session` | 无直接依赖（推荐） | 经 runtime `GetState` | 禁止 server 直写消息轨 |
| `workspace` / `tools` / `hooks` | 禁止直达 | — | 一律经 runtime |
| `tui` | 无依赖 | — | 同为 Surface，互不调用 |
| `nextpas.core` | → 使用 | json / process / socket + http inbound only（M14 R1/R2：`http.base/intf/server/router/sse` + `http.middleware.healthcheck` + `http.websocket` + `http.static` + `vfs.embedded/os`，经 `NewHttpServer/NewRouter` 装配；同端口合流经 `ServeAcceptedHttpConn` 门面转交，禁 `http.impl.*` 直链） | 通用能力可反哺 |

### 5.2 依赖方向约束

```
cli / 进程入口
      ↓
   server (Surface)
      ↓ ServerCommand
   runtime
      ↓
 session · tools · workspace · …
      ↓
   protocol
      ↓
 nextpas.core
```

- server **允许**依赖：protocol + runtime（见 module-registry）
- server **禁止**依赖：workspace、tools、hooks 业务 API
- server **禁止**被 protocol 反向依赖

### 5.3 与 design-conventions VSCode 节对齐

- CLI 模式与 LSP 模式并存；推荐 `code888 server lsp --stdio`
- 插件应可配置 path/args，不硬编码内部 unit
- 插件契约文档化路径：workspace 侧可另文；**server 只保证 LSP 通道稳定**

## 6. 状态机 / 生命周期

server **不拥有 agent 状态机**；仅拥有**传输与连接生命周期**：

```mermaid
stateDiagram-v2
    [*] --> Starting : StartLspServer
    Starting --> Handshaking : 传输已打开
    Handshaking --> Ready : initialize + initialized
    Handshaking --> Failed : 握手失败
    Ready --> Ready : 处理 Request / 推送 Event
    Ready --> ShuttingDown : shutdown
    ShuttingDown --> Exited : exit / 连接关闭
    Failed --> Exited
    Exited --> [*]
```

| 状态 | 含义 |
|------|------|
| Starting | 打开 stdio 或绑定端口 |
| Handshaking | 等待/完成 LSP 初始化 |
| Ready | 接受业务 method，推送通知 |
| ShuttingDown | 拒绝新业务，冲刷队列 |
| Failed / Exited | 错误或正常退出 |

**无状态点**：单次请求处理不应在 server 堆积可变 agent 历史；连接级缓冲仅用于 I/O。

daemon 模式下进程可长期停留在 Ready；stdio 模式通常随宿主退出进入 Exited。

## 7. 不变量

### 7.1 翻译边界

1. **只翻译不执行** — server 将请求变为 `ServerCommand`，不实现 `RunTurn` 业务、不执行工具、不操作 git
2. **单一下行入口** — 所有 agent 意图经 runtime；禁止 server → workspace 直连
3. **事件只含事实** — `ServerEvent` 不携带可执行闭包或策略逻辑

### 7.2 传输与生命周期

4. **两种调用方式** — 至少支持 stdio 与非 stdio（socket/daemon 路径）语义分支（`StartLspServer(stdio)`）
5. **握手后再业务** — Ready 之前不处理业务 method（可返回合法 LSP 错误）
6. **有序关闭** — `shutdown` 后不再接受新业务；`exit` 结束进程/连接

### 7.3 状态与缓存

7. **不持有会话真相** — 消息轨 / Budget / 绑定以 session 为准；server 缓存若存在仅作展示优化且可丢弃
8. **无跨请求隐式 agent 副作用** — 除显式 method 外，不静默改 session

### 7.4 依赖与开发

9. **改动前读 CONTRACT** — 任何补丁前读 [CONTRACT.md](CONTRACT.md)
10. **补丁不跨模块** — 只在 server 加字段/方法
11. **反哺** — 通用 JSON-RPC/传输能力优先评估 `nextpas.core`
12. **错误可映射** — 内部失败必须能变成 JSON-RPC error，且不把密钥等敏感信息写入 params

---

本文件作为 server 层架构文档。后续所有模块契约都必须与此对齐。
