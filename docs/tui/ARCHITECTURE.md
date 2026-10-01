# tui ARCHITECTURE.md

> code888/tui — TUI 架构总览（Phase 0 / **D27** ＋ five-phase 收口 t19）
> 单源与分层以本文件 §1/§5/§8 为准；旧双入口一律以 COMPAT/compat/别名段为准，新代码禁用（sunset 见 §9）。

## 1. 模块位置（单向分层：Surfaces → RuntimePort → Bridge → Runtime）

```
用户 (键盘 / PTY / 终端模拟器)
    ↓
Surfaces
    ├─ cli
    ├─ tui   ← 本模块（facade 唯一边界 → launch 装配 → loop 胶水 → session 核；命令经窄口 → bridge → runtime；呈现经 core.tui）
    └─ server (LSP)
         ↓
RuntimePort 窄口（`code888.tui.port`：IRunPort / ISnapshotPort / IFoldPort / IWorkspacePort；旧 IRuntimePort 仅组合别名 deprecated，下一 Phase 移除）
         ↓
Bridge（`code888.tui.runtimeport`：core git/fs 只读复用＋分类错误码；见 CONTRACT §7）
         ↓
Runtime  (持有 Session，D21)
         ↓
Session · …
         ↓
Protocol
         ↓
nextpas.core.tui  ← 呈现/编辑器高性能唯一正式门面（缺口反哺）
```

- **上层**：终端用户；cli 经 facade `LaunchTui` 启动（唯一边界，白名单见 §9）
- **Agent 邻接**：只依赖 runtime 窄口命令/快照面（registry：`nextpas.core.tui + runtime`）；会话核直连 `workspace.git` 已切到桥内 `IWorkspaceRead.RepoDiscover/DiffQuery` 只读复用，session 不再 `uses workspace.git`（t15）
- **装配**：`tui.launch` 只做只读 fs/path 装配＋策略下沉 `tui.launch.policy`（`ConfirmTrustedProfile` 旧转发仅 COMPAT 一版，下一 Phase 移除）
- **禁止**：workspace / provider HTTP；可写 Session 所有权；facade 直调 render/session/cells/tree/scrollback.projection/blockrender/complete/dirty 内部单元

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 主循环 | `LaunchTui` 装配 → `TuiAppLoop` 薄胶水（tick/dispatch＋EffectToPort；缓存重放/links overlay/折叠持久化/状态泵下沉 `loop.services`；滚动 16ms 与重试 250ms 经 `LoopArbitrateTick` 独立仲裁，空闲帧 `TryIdleSkip` 零拷贝跳过只清脏） |
| 会话核 | `TuiSession` 状态核编排＋窄口装配；facet：`session.state`（守卫/钳制）＋`session.input`（分类/slash）＋复用 `session.clipboard/picker/mermaid/view`；View/Hover 全 facet 本次冻结不做。组合式拆分进行中：刀 1（S45c）左栏会话树整块下沉 `code888.tui.session.tree`，刀 2（S45d）`/resume` 抽屉整块下沉 `code888.tui.session.pickerctl`，刀 3（S45e）指针/hover/选区/滚动条整块下沉 `code888.tui.session.pointerctl`，刀 4（S45f）节点操作模态整块（S22 动作栏 + S43 子树搜索 + S44 对话对比 + 模态载荷 + 单击根块入口 + 动作派发 + 覆盖层渲染）下沉 `code888.tui.session.nodemodal`，刀 5（S45g）复核 overlay / 状态条与 `/status` / 自动补全下沉 `code888.tui.session.review` / `.statusbar` / `.completion`，刀 6（S45h）消息树折叠编排 / 剪贴板编排 / 输入域回写 / S20 子视图渲染下沉 `code888.tui.session.fold` / `.clipop` / `.paste` / `.subviews` 并把状态条预览文本与帧段绘制接进 `.statusbar`；刀 7（S45i）`ApplyEvent` 十段优先级键路下沉 `code888.tui.session.keyroute`（`session.pas` 4309 → **2598** 行 / 220 方法，public 段逐字节零 hunk，方案七刀收口；t13 系列回写至今 2499 行，2026-09-28 实测）。**刀 10（S45l + S45m + S45n + S45o）**：帧渲染面、编辑器派发、流式尾分四刀下沉——① 导航环三方法下沉 `code888.tui.session.navring`（`session.pas` 2605 → 2575 行）；② 帧段绘制面六方法（主列视口 / 右栏四面板栈 / 提示行 / 工作台容器 / 输入区 / B3a 确认盒，147 行）下沉 `code888.tui.session.frame`（2575 → **2499** 行，新单元 302 行）；③ 编辑器消息派发 `TuiSession.DispatchMsgToEditor`（31 行，private）并入 `keyroute` 的 `EditorDispatch`（2499 → **2458** 行）——它与键路里那段键盘侧（`FEditor.HandleKey`）是同一域的两半，落到一起后「输入怎么进编辑器」只有一个归属。④ 流式尾整块（增量快/全路径判定 + 守卫记账，31 行）下沉 `code888.tui.session.stream`（2458 → **2440** 行，新单元 101 行），并删掉两条零调用者的 t16 旧别名（`T16HistoryStable` / `GuardStable`——前者自己的注记就写着「一版过渡，下一 Phase 移除」）。前几刀共用一个注入形状：grok-build `AppRenderParams` 式的一个借用面记录，每帧被回写与 `var` 出参按**地址**借、只读事实按值带。**帧装配决策（`Render` 的段顺序、`FrameOverlaysCb` 的浮层优先级）刻意留在主类**——装配留根、段绘制下沉。刀 2 曾把「帧装配下沉」判为伪切片撤销——**该判定已订正**（只量了 `Render` 与六条回调缝、没量缝底下的段渲染器）。门：四刀各自 public 段逐字节零 hunk（字节数见各刀提交说明）、门测 917 用例 0 失败、check-modules rc=0、真 TTY 两尺寸各 40 帧 diff 0 字节、bench 门 rc=0。主类终值与「≤1200 行 / ≤60 方法」验收线的处置结论见 [plans/session-split-plan](../plans/session-split-plan.md) §6。**刀 8（S45j）+ 刀 9（S45k）终态**：`code888.tui.session.view` 3164 行 / 146 个纯函数按关注点切为 **16 个函数单元 + 1 个 seam 注入契约单元**（`code888.tui.session.view.{geom,coord,sel,fold,hover,frame,modal,panel,slash,review,picker,subview,status,confirm,anim,image,seam}`，行数以 `wc -l src/code888.tui.session.view.*.pas` 实测为准，2026-09-28 为 3674），**类型门面单元已整个删除**；叶单元只说叶类型名、注入契约集中在 `seam`、真类型跟着用它的单元走；14 个消费者各自声明本地类型别名（34 条改写 + 5 个单元补 14 条此前白拿门面的别名 + 1 条常量），零调用点改动。**t13w（Esc 双击 arm + stash，2026-09-28）**：纯判据新单元 `code888.tui.session.escarm`（168 行，零状态零副作用，TTL 800ms 与 grok 同值），会话自持 `FEscArm` + `EscArmActive`/`EscHasStash` 探针 + `EscHintProj` 投影，会话核同族 40→**41** 文件、`session.pas` 2440→**2540** 行 / 220→**222** 方法（2026-09-29 实测，以 `wc -l` / `grep ^(function|procedure) TuiSession\.` 为准）；CONTRACT §4.1 Esc 路由已记 t13w，本节补齐。设计与三仓对照见 [plans/session-split-plan](../plans/session-split-plan.md) §8 |
| 快照渲染 | `TScrollbackRenderer.Render` 单一入口（`RenderSel` 仅 COMPAT 转发；`MapViewRow/MeasureViewShortfall/ClearCache` 内聚世代通知；`InvalidateLastView` 仅 COMPAT 一版；选区哈希每行每帧≤1 次，`LastFrameHashEvals ≤ LastFrameRows`） |
| 单源投影 | `scrollback.projection` 唯一门面（stable-prefix＋指纹＋世代守卫增量；`tree` 仅依赖 `projection/types` 纯面；旧四垫片仅 `scrollback.compat` 一版 deprecated 转发，下一 Phase 移除） |
| 块分发 | `TBlockSubKind` 枚举＋`TBlockRegistry` 显式注入（支持注销；旧 string 注册仅 COMPAT 一版；`file_write/file_edit/file_read` 不可达分支已删除，旧串收敛 `bskTool`） |
| 事件 | KeyPress / CommandInput / RenderState / **SessionPick** / **CancelRequest**（强类型 `TTuiMsg` variant 按 ta* 分载荷；旧 `TuiDispatch(AArg:Int64;AArgStr:string)` 仅 COMPAT 转发 deprecated，下一 Phase 移除） |
| 命令上送 | `TTuiEffect` → 窄口（`IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort`；不本地改 messages） |
| Phase6 面 | 完整 slash、会话列表 picker、状态栏、流式按需刷新（含 stable-prefix 末块增量＋世代守卫 tick 增量） |
| 反哺 | 虚拟列表、syntax、editor buffer 等通用能力进 core.tui |

**禁止**：

- 直接访问 workspace（git / worktree / permission 业务）
- 直接调用 provider 或执行 tools
- 将 `SessionSnapshot` 写回为可变 session 状态
- 绕过 `nextpas.core.tui` 散落终端控制序列

## 3. 核心类型（现行单源；旧双入口仅 COMPAT，见 §9 sunset）

与 [CONTRACT.md](CONTRACT.md) 一致。旧 `TuiEvent/TuiCommand/RunTui(session)/RenderSnapshot` 仅为历史词面，新代码禁用：入口用 `facade.LaunchTui`，事件用 `port.TTuiAction`，载荷用 `app.TTuiMsg+TuiDispatchMsg`，快照用 `port.TSessionSnapshot`（`session` 门面只读镜像零拷贝别名），渲染用 `render.Render` 单入口，投影用 `scrollback.projection`。

```pascal
type TTuiAction = enum { taScrollBy, taScrollToRow, ... }; // 单源见 code888.tui.port
type TTuiMsg = record Action: TTuiAction; Text: string; case Integer of ... end; // 强类型 variant，string 不进 union
type TTuiEffect = record Kind: TTuiEffectKind; Payload: string; end; // 唯一 IO 出口
type TTuiSnapHandle = record Ref: Pointer; Gen: Int64; end; // 不透明快照句柄，取代裸 Model:Pointer（旧字段仅 COMPAT）
type IRunPort = interface ... end; // turn 生命周期
type ISnapshotPort = interface ... end; // 轮询只读镜像/流尾/优化/问询
type IFoldPort = interface ... end; // 折叠 Id 取回/写回
type IWorkspacePort = interface(IWorkspaceRead) ... end; // RepoDiscover/DiffQuery 只读＋目录/状态/根
// IRuntimePort = interface(IRunPort, ISnapshotPort, IFoldPort, IWorkspacePort) deprecated 组合别名一版，下一 Phase 移除

function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig = nil): Integer; // facade 唯一边界
procedure ProjectMessage(...); // 仅 scrollback.compat 一版 deprecated 转发，新代码用 projection.ProjectMessage
```

### 3.1 类型与入口角色（现行）

| 符号 | 架构角色 | 备注 |
|------|----------|------|
| `TTuiAction`（port） | 内部事件泵判别单源 | input 与 app 同向依赖本端口，不跨模块作持久协议 |
| `TTuiMsg`（app） | 强类型 dispatch 载荷 | `TuiMsg*` 助手构造；旧 `AArg:Int64+AArgStr:string` 仅 COMPAT |
| `TTuiEffect` | 出站用户意图 | Kind/Payload；`EffectToPort` 经窄口出桥 |
| `LaunchTui`（facade） | 阻塞式 Surface 唯一边界入口 | 只做装配；白名单见 §9 |
| `TScrollbackRenderer.Render` | 纯渲染单入口 | 输入只读模型＋世代通知内聚时序 |
| `scrollback.projection` | 投影单源 | Model 仅编排委托；tree 经此派生 |
| `TSessionSnapshot`（port 别名） | 外来只读镜像 | 定义在 session CONTRACT，经门面透传，零拷贝别名 |

### 3.2 屏幕分区（逻辑，非强制 API；几何以 `LAYOUT.md §3-§4` + `code888.tui.layout` 为准）

| 区域 | 数据来源 | 更新时机 |
|------|----------|----------|
| 消息轨区（含左树/右栏装饰扩展） | `snapshot.messages` + `TuiLayoutTree` rect 集 | RenderState / 新消息 |
| 状态栏（容器内状态行；short 并入 composer） | `snapshot.state` / budget | 状态变化 |
| 输入区（容器内输入区；工作台容器 + 提示行 + 子视图区） | 本地编辑缓冲 | KeyPress |
| 逻辑根提示 | `snapshot.root` | 绑定变化后的快照 |
| 顶部留白（tall=1） | 布局断点 | 高度档变化 |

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

### 4.1 RunTui 时序（现行经 LaunchTui＋窄口；旧 RunTui(session) 词面已废）

```mermaid
sequenceDiagram
    participant User as 用户
    participant TUI as tui.RunTui
    participant Core as nextpas.core.tui
    participant RT as runtime
    participant Sess as session

    User->>TUI: 启动（cli 或程序）
    TUI->>Core: 进入备用屏 / 布局初始化
    TUI->>RT: 窄口 PollSnapshot / PollStreamTail（经 bridge）
    RT-->>TUI: TSessionSnapshot（只读镜像零拷贝别名）
    TUI->>Core: 首屏 Render（单入口＋世代通知）

    loop 事件循环
        User->>TUI: 按键 / 命令
        alt 普通输入
            TUI->>TUI: 更新输入缓冲 + 局部重绘
        else 发送 / 斜杠命令
            TUI->>RT: TTuiEffect → IRunPort（RunTurn / Cancel / …）
            RT->>Sess: 追加消息 / 扣 Budget 等
            RT-->>TUI: 完成或事件
            TUI->>RT: 窄口 PollSnapshot（stable-prefix 增量投影＋世代守卫）
            TUI->>Core: Render（单入口）
        else 外部状态变化
            TUI->>RT: 窄口 PollSnapshot
            TUI->>Core: Render（单入口）
        end
    end

    User->>TUI: quit（efQuit 经窄口 Quit）
    TUI->>Core: 恢复终端
```

### 4.2 只读快照路径

```mermaid
flowchart LR
    A[任意触发重绘] --> B[窄口 PollSnapshot / PollStreamTail]
    B --> C[TSessionSnapshot 只读镜像（零拷贝别名）]
    C --> D[Render 单入口＋世代通知]
    D --> E[像素/字符单元经 core.tui]
    C -.->|禁止写回| F[Session 可变状态]
```

## 5. 邻模块交界

### 5.1 交界表

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `session` | → 只读 | 窄口 `PollSnapshot` → `TSessionSnapshot`（门面只读镜像零拷贝别名） | 渲染唯一数据源之一；`session.pas` 不再 `uses workspace.git`（零检出） |
| `runtime` | → 命令 | `IRunPort`（RunTurn / Cancel / …，映射自 `TTuiEffect`）＋桥分类错误码 `TTuiBridgeErr` | 不本地执行 agent；优化失败可诊断（`LastErrorCode`＋内存日志） |
| `protocol` | → 只读类型 | `Message` / `Part` 展示 | 不实现协议行为 |
| `cli` | ← 启动 | 进入交互模式时调用 facade `LaunchTui` | 无循环依赖 |
| `server` | 无 | — | 同为 Surface，互不调用 |
| `workspace` | **经桥只读** | `IWorkspaceRead.RepoDiscover/DiffQuery`（桥内复用 core git/fs 只读面，失败收敛不抛） | 会话核/装配点不再直连 `workspace.git/permission` 写路径与策略实现（`launch` 仅只读装配＋策略下沉 `launch.policy`） |
| `nextpas.core.tui` | → **必须** | 绘制与输入原语 | D10 |
| M-memo 备忘录 | 内聚 | `code888.tui.memo`（codec 纯面零 IO，含 `session_ref` 可选来源备注 + 本会话筛纯面）＋`code888.tui.memostore`（落盘桥，IO 只在此）＋`code888.tui.session.memoctl`（overlay 组合面，落盘只经 memostore；当前会话经 `SetMemoSession` 注入，快照换装自动落账）；归属项目工作区桶，落盘 `<home>/memo/<key>/inbox/<id>.json` 写一次＋`index.json` 派生台账（禁 SQLite，D19）；入口 `/memo`→`efMemoOpen`→loop 直调会话 `OpenMemo`（review 同形，无窄口）；详见 CONTRACT §39 | 用户主权显式跨会话数据（默认开；与 tools.memory agent 管线默认关区分） |

### 5.2 依赖方向约束（现行窄口；旧直连已切流）

```
用户
 ↓
tui(facade/launch/loop/session) ──TTuiEffect──► port 窄口 ──► bridge ──► runtime ──► session
 │                                                  │
 │◄── TSessionSnapshot 只读镜像（零拷贝别名）───────┘
 │
 ├──► nextpas.core.tui
 ├──► protocol（只读类型）
 └──► core git/fs 只读面（仅 bridge/launch 装配只读路径经包装发现）
```

- tui 会话核/装配点 **不得** `uses workspace.git` 写路径／`workspace.permission` 策略／`code888.runtime` 实现（`session.pas` 零检出；`launch` 接口零深引，`ConfirmTrustedProfile` 下沉 `launch.policy`）
- facade 白名单 `grep -n "^  code888" src/code888.tui.facade.pas` 仅允许 config/launch/port/theme 四族（2026-09-28 实测 4 行；t08 是允许式白名单，含 loop/app 前缀不代表有用到）；禁止直调 render/session/cells/tree/scrollback.projection/blockrender/complete/dirty 内部单元（t08 grep 门测）
- scrollback 唯一门面＋projection 单源：`tree` 仅依赖 `protocol/scrollback.types/projection` 纯面；deprecated 仅 `scrollback.compat` 一版转发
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
2. **不得直接访问 workspace 写路径** — 仓储发现/差异查询一律经桥内 `IWorkspaceRead` 只读面（core git/fs 复用，失败收敛不抛）；会话核 `uses workspace.git` 零检出
3. **依赖朝内** — 只发窄口命令、只读快照镜像；不反向依赖被调用方实现细节；facade 白名单见 §9（t08 grep 门测）

### 7.2 数据与渲染

4. **快照只读** — `Render` 单入口输入只读模型/镜像；禁止经 UI 写 messages（投影经 `projection` 单源，stable-prefix＋世代守卫增量）
5. **命令上送** — 所有改变会话/agent 的操作经 `TTuiEffect` → 窄口 → runtime（`TuiDispatchMsg` 纯函数无 IO）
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

## 8. 应用内架构（Dispatch / 三区 / 单源收口）

权威能力表见 **CONTRACT §4**（现行窄口/facet/单源均已落约）。可选 UX 对照：[DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md)（附录）。

```text
event_loop (nextpas.core.tui App)
  → TuiDispatchMsg(TTuiMsg)  // 纯同步，无 IO；旧 TuiDispatch 仅 COMPAT 转发
  → effects[]                // IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort 窄口出桥
  → projection 单源          // → ScrollbackEntry[]（stable-prefix＋指纹＋世代守卫）
  → Render 单入口 via core.tui // 唯一正式呈现路径；缺口反哺 core
```

| 子系统 | 职责 | 单源/边界 |
|--------|------|-----------|
| layout（断点/列预算/rect 装配） | 宽×高断点 + 三列预算 + 工作台纵向分轨；纯函数零 IO | `code888.tui.layout` 唯一装配入口 `TuiLayoutTree`（消费见 `LAYOUT.md §3-§4`）；渲染只消费 rect |
| scrollback（Model＋projection/layout/viewport/mermaid/types） | 块类型、滚动、折叠、选中；Model 仅编排委托 | `scrollback.projection` 唯一门面；旧四垫片仅 `scrollback.compat` 一版 deprecated 转发（下一 Phase 移除） |
| tree/nav | 响应树派生＋导航环 | 仅依赖 `protocol/scrollback.types/projection` 纯面 |
| blockrender | 块→行流分发 | `TBlockSubKind` 枚举＋`TBlockRegistry` 显式注入；旧 string 注册仅 COMPAT 一版 |
| render | 视口增量写屏 | `Render` 单一入口；`RenderSel` 仅 COMPAT 转发；选区哈希每行每帧≤1 |
| dirty | 脏行标记 | QWord fast-path（行<64）＋显式集合任意高度权威；`TuiMarkDirtyFull` 为直写 cell 迁移目标 |
| cells（runtimeport.cells） | 快照镜像/流尾分段/confirm/折叠/优化 cell | 尾缓冲分段追加只存引用零拷贝＋容量倍增均摊 O(1)（拷贝字节≤O(delta)；端到端 O(1) 由 t16 tick 快路径成立） |
| complete | 输入补全 | 前缀腿恒执行＋子串腿仅前缀零命中且防抖≥50ms；filter 一次规范化缓存复用 |
| composer/input | 输入 + slash 触发 | `session.input` 纯分类/slash；`Msg` 构造经 `app.TuiMsg*` |
| slash | Registry（TuiBuiltin \| AgentBuiltin） | const 入参纯派生 |
| status | 状态栏投影 | `app.status`＋`statusproc`（外进程段单槽＋活性门） |
| session.state | 快照守卫/钳制/hint/todo/confirm 纯面 | `TSessionSnapGuard` 值语义零堆；`SessionRetryDecayS` 单源 |
| dispatch/effects | 可测状态机 + runtime 边界 | `TuiDispatchMsg` 纯函数；`EffectToPort` 经窄口 |
| loop.services | 缓存重放/links overlay/折叠持久化/状态泵＋节拍仲裁 | `LoopArbitrateTick`（16ms 优先于 250ms，互不覆盖）；`TryIdleSkip` 零拷贝跳过 |
| launch/launch.policy | 只读装配＋策略下沉 | `ConfirmTrustedProfile` 下沉 policy；旧转发仅 COMPAT 一版 |
| facade | 唯一边界 | 白名单见 §9（t08 grep 门测） |

## 9. 边界白名单与 sunset（t19 落约，新代码零用旧路径）

- facade 白名单：`grep -n "^  code888" src/code888.tui.facade.pas` 仅允许 `config/launch/port/theme` 四族（2026-09-28 实测 4 行；`loop/app` 不在 facade 直引——t08 白名单是允许式，含 loop/app 前缀不代表有用到；与 CONTRACT §10 对齐）；禁止直调 `render/session/cells/tree/scrollback.projection/blockrender/complete/dirty` 内部单元（门测见 `tests/tui/test_runner`）。
- 类型边界：`Model: Pointer` 仅 COMPAT 段（规范用 `Snap: TTuiSnapHandle` 不透明句柄）；`AArg: Int64+AArgStr` 仅 `TuiDispatch` COMPAT 转发一段；`IRuntimePort =` 仅组合别名一行 deprecated；`session.pas` 内 `InvalidateLastView` 零检出（时序由 `Render` 世代通知内聚）。
- 单源边界：`scrollback.pas` 兼容壳已删除（K4.2；调用方直引 `scrollback.model`，`deprecated/ProjectMessage/MessageBlockCount/StatusGlyph` 仅 `scrollback.compat` 一版转发＋迁移指引）；`blockrender.pas` 内 `'file_write'/'file_edit'/'file_read'` 非 COMPAT 零检出，`GRegistry` 全局直写零检出（`GDefault` 单例仅默认委托，新代码用显式 `TBlockRegistry`）。
- sunset 时限：旧组合别名／旧弱类型 `TuiDispatch`／`ApplyAction`／`RenderSel`／`InvalidateLastView`／`scrollback.compat` 四垫片／`blockrender` 旧 string 注册／`launch.ConfirmTrustedProfile` 转发各保留一版并标 `deprecated`＋TODO，**下一 Phase 移除**；新代码零用旧路径（t18a 门禁 allowlist grep）。
- 性能阈值：`bench_tui` `DELTA_10K≤50ms`、`COMPLETE_2000≤30ms`、`VIEWPORT_200R≤16ms`、`SELHASH每行每帧≤1`、相对 t00 基线退化≥10% 即 fail；详见 [PERFORMANCE.md](PERFORMANCE.md) §4.3。

### 相关

- [CONTRACT.md](CONTRACT.md) D27  
- [DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md)（可选附录）  
- [tests/focused-gate.md](tests/focused-gate.md) TC-D27-*  
- [../design-conventions.md](../design-conventions.md) §0 / D10/D21/D27  
- [../plans/core-tui-gap.md](../plans/core-tui-gap.md)  

---

本文件作为 tui 层架构文档。公开 API 以 CONTRACT 为准。
