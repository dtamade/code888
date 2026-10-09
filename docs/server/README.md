# server/README.md

> **状态**：M12 DONE（收口判定 [**CLOSEOUT-M12.md**](./CLOSEOUT-M12.md)，2026-08-17）+ **superset 行 DONE（2026-08-31 S16：`TSupersetRow/TChildSummary` 80ch + 单游标 `?cursor=base64(lastActiveAt+id)&limit=64`）** · 门测 `make test-server` · 权威 [`CONTRACT`](./CONTRACT.md) §4.3 · [`ARCHITECTURE`](./ARCHITECTURE.md) §3.3 · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/server — LSP / JSON-RPC 服务器导航（Phase 0）

## 1. 模块职责

server 是 code888 的**外部集成入口**，位于五平面中的第 1 层（Surfaces），与 cli / tui 并列。它把 VSCode 插件、IDE 扩展等外部编辑器通过 **LSP / JSON-RPC** 接到 agent 运行时。

```
用户 (VSCode 插件 / IDE / 脚本)
    ↓ LSP / JSON-RPC（stdio 或 socket）
server (协议翻译 + 生命周期)  ← 本模块
    ↓ ServerCommand / 回推 ServerEvent
Runtime  (agent 状态机)
    ↓
Session · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event …)
```

**核心职责**：

- 启动并管理 LSP 服务器生命周期（stdio / socket 两种传输）
- 将外部请求翻译为 `ServerCommand`，交给 runtime 状态机
- 将 runtime / 会话侧事件包装为 `ServerEvent` 推送回客户端
- 支持 daemon 模式常驻后台，供多个编辑器实例共享连接

**明确不负责**：

- 不执行 agent 语义（不 `RunTurn` 内部逻辑、不推进业务状态机细节）
- 不直接操作 workspace / git / tools / hooks
- 不缓存 agent 会话真相源（真相在 session；server 只做通道）
- 不实现权限裁决、Budget 扣减、worktree 生命周期

一句话：**server 只翻译，不执行**。

## 2. 核心概念

### 2.1 ServerCommand

外部编辑器发来的请求，统一包装为 `ServerCommand` 后注入 runtime：

```pascal
type ServerCommand = record
  method : string      // LSP method，如 "initialize" / "textDocument/completion"
  params : JSONValue   // 原始 JSON 参数，由具体 handler 解析
end;
```

`method` 是协议方法名；`params` 保持原始 JSON，避免在 server 层过早绑定 agent 领域类型。翻译边界在 handler：合法请求 → runtime 可消费的命令；非法请求 → JSON-RPC 错误响应。

### 2.2 ServerEvent

runtime / session / workspace 侧产生、需要推送给客户端的通知：

```pascal
type ServerEvent = record
  notification : string  // 通知类型，如 "code888/progress"
  params       : JSONValue
end;
```

典型通知：进度（`code888/progress`）、诊断、会话状态变更、取消完成。事件只携带**事实载荷**，不携带处理逻辑。

### 2.3 传输模式：stdio vs daemon

| 模式 | 启动方式 | 连接模型 | 适用场景 |
|------|----------|----------|----------|
| stdio | `code888 server lsp --stdio` | 单进程、stdin/stdout 一条连接 | VSCode 插件默认；进程生命周期与编辑器扩展宿主绑定 |
| daemon | `code888 server daemon [--addr 127.0.0.1] [--port N] [--uds <path>]` | 监听端口或 UDS，多客户端可连 | 多窗口共享、调试、远程 |

实际入口以 [`CONTRACT.md`](./CONTRACT.md) §6 为准：`RunLspStdioServer`（stdio）/ `RunAgentDaemon`（TCP）/ `RunAgentDaemonUds`（UDS）。

### 2.4 协议翻译边界

```
LSP Request  ──translate──► ServerCommand ──► runtime
runtime/session Event ──wrap──► ServerEvent ──► LSP Notification
```

允许：JSON-RPC 帧读写、initialize 能力协商、method 路由表、错误码映射。  
禁止：在 server 内直接 git、直接改 session 消息轨、直接调 provider。

## 3. 公开入口（+ 类型速查）

### 3.1 核心函数

| 入口 | 签名 | 说明 |
|------|------|------|
| stdio | `RunLspStdioServer` | 阻塞式 stdio 服务循环；`cli ccServerLsp --stdio` 路径 |
| daemon | `RunAgentDaemon` / `RunAgentDaemonUds` | TCP 或 UDS 监听循环；`cli ccServerDaemon` 路径 |

```pascal
{ W2/P0-2: 尾参 ATenant 为段统计租户注入（不做准入；CLI 恒传 ''），缺席即本地聚合键 '' }
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
procedure RunAgentDaemon(const AHome, AAddr: string; const APort: UInt16;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');
procedure RunAgentDaemonUds(const AHome, AUdsPath: string;
  const AAuthToken: string = ''; const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False; const ATenant: string = '');
```

生命周期：启动 → 握手（`initialize` / `initialized`）→ 请求循环 → 关闭（`shutdown` / `exit`）。

### 3.2 公开类型速查

```pascal
type ServerCommand = record
  method : string
  params : JSONValue
end;

type ServerEvent = record
  notification : string
  params       : JSONValue
end;
```

完整契约、开发约束见 **[CONTRACT.md](CONTRACT.md)**。架构、时序与不变量见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

### 3.3 实际 unit 布局（与 `src/code888.server.*.pas` 一致）

```
src/
├── code888.server.facade.pas     # RunLspStdioServer / RunAgentDaemon[Uds] 装配入口
├── code888.server.transport.pas # stdio 传输与消息循环
├── code888.server.rpc.pas       # JSON-RPC 帧编解码
├── code888.server.agent.pas     # method → runtime 路由与 session 池
├── code888.server.daemon.pas    # TCP/UDS Accept 循环与优雅关停
├── code888.server.gate.pas      # 同 session 跨连接串行门闩
├── code888.server.auth.pas      # daemon 鉴权 token 解析
├── code888.server.schema.pas    # 静态 JSON Schema 导出
├── code888.server.superset.pas  # superset 行与分页
└── code888.server.conn.pas      # 连接出站队列与 writer 线程
```

## 4. 典型用法

### 4.1 CLI 启动 LSP（stdio）

```bash
# VSCode 插件典型调用（design-conventions §6）
code888 server lsp --stdio
```

### 4.2 CLI 启动 daemon

```bash
code888 server daemon --addr 127.0.0.1 --port 9999
# 多编辑器实例可连接同一 daemon；另可用 --uds <path> 走 UDS 控制面
```

### 4.3 程序内启动

```pascal
uses
  code888.server.facade;

begin
  // VSCode 子进程模式经 cli ccServerLsp 进入 RunLspStdioServer
  RunLspStdioServer(nil, False);
end.
```

### 4.4 插件集成流程

1. 插件启动子进程 `code888 server lsp --stdio`
2. 发送 `initialize`，协商能力
3. 发送 `initialized`，进入就绪
4. 通过 `textDocument/didOpen` 等同步文档（若启用）
5. 自定义 method 或标准补全等请求 → 内部译为 `ServerCommand` → runtime
6. 监听 `code888/progress` 等 `ServerEvent` 通知
7. 退出：`shutdown` + `exit`

### 4.5 VSCode settings 示意

```json
{
  "code888.server.path": "code888",
  "code888.server.args": ["server", "lsp", "--stdio"],
  "code888.server.trace": "verbose"
}
```

### 4.6 请求翻译示意（伪代码）

```pascal
procedure OnJsonRpcRequest(method: string; params: JSONValue; id: JSONValue);
var
  cmd: ServerCommand;
begin
  cmd.method := method;
  cmd.params := params;
  // 只翻译并投递；不在此执行 agent 语义
  Runtime.SubmitServerCommand(cmd);
  // 异步结果通过 ServerEvent 或 JSON-RPC response 回写
end;
```

## 5. 依赖与边界

### 5.1 允许依赖

| 邻模块 | 方向 | 说明 |
|--------|------|------|
| `runtime` | → 调用 | 投递 `ServerCommand`；消费状态/事件以回推客户端 |
| `protocol` | → 类型 | 载荷语义对齐 `Message` / `Part` / `Event`（不实现协议行为） |
| `cli` | ← 被启动 | `server lsp --stdio` 进 `RunLspStdioServer`；`server daemon` 进 `RunAgentDaemon[Uds]`；`server schema` 导出静态 schema |
| `nextpas.core` | → 基础 | JSON、进程 I/O、socket 等通用能力；可反哺 |

### 5.2 禁止依赖 / 禁止行为

- **禁止**直接 `uses` workspace / git / tools / hooks 做业务
- **禁止**在 server 内实现 Budget、权限裁决、worktree 创建
- **禁止**把 agent 状态机细节泄漏为「server 私有状态真相」
- **禁止**跳过 runtime 直接改 session 消息轨

### 5.3 依赖方向图

```
cli ──server lsp/daemon/schema──► server ──ServerCommand──► runtime
                              │                         │
                              │◄──── events / snapshot ─┘
                              │
                              └── types ──► protocol
外部编辑器 ◄── LSP/JSON-RPC ──► server
```

module-registry：`server` 允许依赖 `protocol + runtime`（+ core json/process/net）；truth level = **source-contract**。

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开入口、开发契约（改代码前必读）— **实际入口以 §6 为准**（`RunLspStdioServer`/`RunAgentDaemon[Uds]`）· **superset 行 `TSupersetRow/TChildSummary` 见 CONTRACT §4.3**（`display_title` 80ch/`childSummary`/`lastActiveAt`/`workspaceKey`/`status` + `?cursor=base64(lastActiveAt+id)&limit=64`） |
| [CLOSEOUT-M12.md](CLOSEOUT-M12.md) | 模块收口判定（2026-08-17：必达面全闭 + 装配一致性五维度 + 挂账清零） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、数据流、时序、状态机、不变量 · **superset 数据流见 §3.3/§4**（`SessionChildSummary + BuildSupersetRow`） |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误与依赖门测 |
| [../cli/README.md](../cli/README.md) | `server lsp` 分发入口 |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | `RunTurn` / `GetState` / `Cancel` |
| [../protocol/README.md](../protocol/README.md) | 消息与事件类型语义 |

### 6.1 演进路线（2026-08-14 对照登记）

| 阶段 | 内容 | 状态 |
|------|------|------|
| Phase 1-2（M12 S1-S14） | stdio LSP + TCP daemon + 多客户端并发 + gate 串行 + 非阻塞控制面 | **已 DONE**（本页状态行 = M12 DONE，S14 后不再列未实现占位） |
| Phase 3（后置刀） | daemon 鉴权（127.0.0.1 默认 + env 密码或首启 secret）+ **UDS 控制面** + 通知订阅退订（per-connection 过滤表）+ **superset 行 S16（2026-08-31）** | **已 DONE**（后置刀 2026-08-15 + superset 2026-08-31） |
| Phase 4 | schema 导出已 DONE（S15 静态 `BuildServerSchema` + `server schema`）；`session/load`·fork 已 DONE（刀 17 本体 / 刀 18 fork，见 CONTRACT §4.2） | 已 DONE |

> **MCP / ACP 服务角色与进程 / PTY RPC 非本 Phase**（D24 契约边界已多次论证；需另行设计论证后再入契约）。

---
| [../design-conventions.md](../design-conventions.md) | VSCode/LSP 集成信条（§6）、五平面 |
| [../module-registry.md](../module-registry.md) | owner、允许依赖、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |

### 6.1 开发指南（摘要）

1. **改动前必读** `CONTRACT.md` 与本 README 边界表
2. 补丁只在 server 模块内加字段/方法，不跨模块塞 agent 逻辑
3. 通用传输/JSON-RPC 帧能力若更适合 `nextpas.core`，必须反哺
4. server **只做协议翻译**，不缓存 agent 真相源
5. 命名：`code888.server.*.pas`；测试：`docs/server/tests/`

### 6.2 Phase 规划

| Phase | 内容 |
|-------|------|
| 0 | 契约骨架 + 文档（当前） |
| 1 | 最小 LSP + initialize/shutdown + stdio |
| 2 | textDocument 同步 + 自定义通知 |
| 3 | daemon + 多客户端 |

---

本文件作为 server 层导航。后续所有模块契约都必须与此对齐。
