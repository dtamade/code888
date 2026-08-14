# tui ARCHITECTURE.md

> code888/tui — TUI 架构总览（Phase 0 / **D27**）

## 1. 模块位置

```
用户 (键盘 / PTY / 终端模拟器)
    ↓
Surfaces
    ├─ cli
    ├─ tui   ← 本模块（Agent 命令 → runtime；呈现 → core.tui）
    └─ server (LSP)
         ↓
Runtime  (持有 Session，D21)
         ↓
Session · …
         ↓
Protocol
         ↓
nextpas.core.tui  ← 呈现/编辑器高性能唯一正式门面（缺口反哺）
```

- **上层**：终端用户；cli 可启动 `RunTui(rt)`  
- **Agent 邻接**：只依赖 runtime 命令/快照面（registry：`nextpas.core.tui + runtime`）  
- **禁止**：workspace / provider HTTP；可写 Session 所有权  

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 主循环 | `RunTui(rt)`：事件泵、slash、picker、重绘 |
| 快照渲染 | `RenderSnapshot`：immutable；代码块走 core 代码视图 |
| 事件 | KeyPress / CommandInput / RenderState / **SessionPick** / **CancelRequest** |
| 命令上送 | `TuiCommand` → runtime（不本地改 messages） |
| Phase6 面 | 完整 slash、会话列表 picker、状态栏、流式按需刷新 |
| 反哺 | 虚拟列表、syntax、editor buffer 等通用能力进 core.tui |

**禁止**：

- 直接访问 workspace（git / worktree / permission 业务）
- 直接调用 provider 或执行 tools
- 将 `SessionSnapshot` 写回为可变 session 状态
- 绕过 `nextpas.core.tui` 散落终端控制序列

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致。

```pascal
type TuiEvent = enum {
  KeyPress
  CommandInput
  RenderState
}

type TuiCommand = record
  op   : string
  args : JSONValue
end;

function RunTui(session: Session): void;
function RenderSnapshot(snapshot: SessionSnapshot): void;
```

### 3.1 类型与入口角色

| 符号 | 架构角色 | 备注 |
|------|----------|------|
| `TuiEvent` | 内部事件泵判别 | 不跨模块作为持久协议 |
| `TuiCommand` | 出站用户意图 | op/args 稳定扩展 |
| `RunTui` | 阻塞式 Surface 入口 | 持有循环，不持有会话真相 |
| `RenderSnapshot` | 纯渲染入口 | 输入必须为只读快照 |
| `Session` / `SessionSnapshot` | 外来类型 | 定义在 session CONTRACT |

### 3.2 屏幕分区（逻辑，非强制 API）

| 区域 | 数据来源 | 更新时机 |
|------|----------|----------|
| 消息轨区 | `snapshot.messages` | RenderState / 新消息 |
| 状态栏 | `snapshot.state` / budget | 状态变化 |
| 输入区 | 本地编辑缓冲 | KeyPress |
| 逻辑根提示 | `snapshot.root` | 绑定变化后的快照 |

## 4. 数据流

```mermaid
flowchart TD
    K[键盘 / 终端] --> P[PollTuiEvent]
    P --> E{TuiEvent}
    E -->|KeyPress| IB[输入缓冲]
    E -->|CommandInput| PC[Parse → TuiCommand]
    E -->|RenderState| RS[RenderSnapshot]
    IB -->|行确认| PC
    PC --> RT[runtime]
    RT --> SES[session]
    SES --> SNAP[SessionSnapshot]
    SNAP --> RS
    RS --> CORE[nextpas.core.tui]
    CORE --> SCR[终端屏幕]

    subgraph tui 边界
        P
        E
        IB
        PC
        RS
    end
```

### 4.1 RunTui 时序

```mermaid
sequenceDiagram
    participant User as 用户
    participant TUI as tui.RunTui
    participant Core as nextpas.core.tui
    participant RT as runtime
    participant Sess as session

    User->>TUI: 启动（cli 或程序）
    TUI->>Core: 进入备用屏 / 布局初始化
    TUI->>Sess: GetState()
    Sess-->>TUI: SessionSnapshot
    TUI->>Core: 首屏 RenderSnapshot

    loop 事件循环
        User->>TUI: 按键 / 命令
        alt 普通输入
            TUI->>TUI: 更新输入缓冲 + 局部重绘
        else 发送 / 斜杠命令
            TUI->>RT: TuiCommand → RunTurn / Cancel / …
            RT->>Sess: 追加消息 / 扣 Budget 等
            RT-->>TUI: 完成或事件
            TUI->>Sess: GetState()
            TUI->>Core: RenderSnapshot
        else 外部状态变化
            TUI->>Sess: GetState()
            TUI->>Core: RenderSnapshot
        end
    end

    User->>TUI: quit
    TUI->>Core: 恢复终端
```

### 4.2 只读快照路径

```mermaid
flowchart LR
    A[任意触发重绘] --> B[GetState]
    B --> C[SessionSnapshot 副本]
    C --> D[RenderSnapshot]
    D --> E[像素/字符单元经 core.tui]
    C -.->|禁止写回| F[Session 可变状态]
```

## 5. 邻模块交界

### 5.1 交界表

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `session` | → 只读 | `GetState` → `SessionSnapshot` | 渲染唯一数据源之一 |
| `runtime` | → 命令 | `RunTurn` / `Cancel` / 映射自 `TuiCommand` | 不本地执行 agent |
| `protocol` | → 只读类型 | `Message` / `Part` 展示 | 不实现协议行为 |
| `cli` | ← 启动 | 进入交互模式时调用 `RunTui` | 无循环依赖 |
| `server` | 无 | — | 同为 Surface，互不调用 |
| `workspace` | **禁止** | — | CONTRACT 不变量 |
| `nextpas.core.tui` | → **必须** | 绘制与输入原语 | D10 |

### 5.2 依赖方向约束

```
用户
 ↓
tui ──TuiCommand──► runtime ──► session
 │                     │
 │◄── Snapshot ────────┘
 │
 ├──► nextpas.core.tui
 └──► protocol（只读类型）
```

- tui **不得** `uses` workspace 业务 unit 作为渲染/输入路径
- tui **不得** 反向被 protocol 依赖
- 配置：只读展示用字段可由装配注入；tui 不写 config 文件

## 6. 状态机 / 循环状态

tui **不实现 agent 状态机**；仅维护 **UI 循环状态**：

```mermaid
stateDiagram-v2
    [*] --> Init : RunTui
    Init --> IdleUI : 首屏完成
    IdleUI --> Editing : KeyPress 可打印
    Editing --> IdleUI : 取消编辑
    Editing --> Dispatching : CommandInput / 发送
    IdleUI --> Dispatching : 斜杠命令
    Dispatching --> WaitingAgent : 已上送 runtime
    WaitingAgent --> Redraw : RenderState / 完成
    Redraw --> IdleUI : RenderSnapshot 完成
    IdleUI --> Exiting : quit
    WaitingAgent --> Exiting : quit（可先 Cancel）
    Exiting --> [*] : 恢复终端
```

| UI 状态 | 含义 |
|---------|------|
| Init | 初始化 core.tui 与布局 |
| IdleUI | 等待输入；可显示最新快照 |
| Editing | 行编辑缓冲非空 |
| Dispatching | 正在解析/上送 `TuiCommand` |
| WaitingAgent | 等待 runtime 回合（可显示 Inferring 等） |
| Redraw | 执行 `RenderSnapshot` |
| Exiting | 清理终端状态 |

Agent 的 Idle/Inferring/… 来自快照的 `state` 字段，**画在** UI 上，不由 tui 推进。

## 7. 不变量

### 7.1 门面与依赖

1. **必须使用 nextpas.core.tui** — 终端能力唯一门面（CONTRACT / D10）
2. **不得直接访问 workspace** — 无 git/worktree/file 业务路径
3. **依赖朝内** — 只发命令、只读快照；不反向依赖被调用方实现细节

### 7.2 数据与渲染

4. **快照只读** — `RenderSnapshot` 输入 immutable；禁止经 UI 写 messages
5. **命令上送** — 所有改变会话/agent 的操作经 `TuiCommand` → runtime
6. **逻辑根只展示** — `snapshot.root` 仅显示；切换根经 runtime/workspace 命令链

### 7.3 交互与生命周期

7. **事件驱动重绘** — 以 `RenderState` / 明确触发为主，避免纯忙轮询烧 CPU
8. **退出恢复终端** — `RunTui` 结束必须恢复光标/屏（经 core.tui）
9. **Cancel ≠ 丢树** — UI 上的取消只映射 runtime.Cancel，不暗示删 worktree（D16）

### 7.4 开发约束与 D27

10. **改动前读 CONTRACT**  
11. **补丁不跨模块塞逻辑**  
12. **强制反哺 core.tui** — 通用 widget/代码视图/编辑器内核不在 code888 长期分叉  
13. **无第二套 TUI 框架**  
14. **流式 UI 不解析 SSE** — 只消费 Snapshot / runtime 事件  

## 8. 应用内架构（Dispatch / 三区）

权威能力表见 **CONTRACT §4**。可选 UX 对照：[DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md)（附录）。

```text
event_loop (nextpas.core.tui App)
  → dispatch(Action)     // 纯同步，无 IO
  → effects[]            // RunTurn / Cancel / LoadSession / ListSessions / Quit
  → project(Snapshot)    // → ScrollbackEntry[]
  → render via core.tui  // 唯一正式呈现路径；缺口反哺 core
```

| 子系统 | 职责 |
|--------|------|
| scrollback | 块类型、滚动、折叠、选中 |
| composer | 输入 + slash 触发 |
| slash | Registry（TuiBuiltin \| AgentBuiltin） |
| status | 状态栏投影 |
| dispatch/effects | 可测状态机 + runtime 边界 |

### 相关

- [CONTRACT.md](CONTRACT.md) D27  
- [DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md)（可选附录）  
- [tests/focused-gate.md](tests/focused-gate.md) TC-D27-*  
- [../design-conventions.md](../design-conventions.md) §0 / D10/D21/D27  
- [../plans/core-tui-gap.md](../plans/core-tui-gap.md)  

---

本文件作为 tui 层架构文档。公开 API 以 CONTRACT 为准。
