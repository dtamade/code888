unit code888.tui.loop.services;

{**
 * M13 t13a — 事件泵独立服务：缓存重放 / links overlay / 折叠持久化 / 状态泵。
 * t13b — 节拍独立仲裁 + 空闲零整屏拷贝 + 重建 guard。
 *
 * loop.pas 只留 tick/dispatch 胶水（OnInit/Render/HandleEvent/OnTick 编排 +
 * EffectToPort）；本单元持有四组可独立测试的状态与纯编排：
 *   - TLoopRenderCache：S45 空闲帧跳过（零拷贝 + DirtyRows 清零 + 尺寸守卫）
 *   - TLoopLinkOverlay：刀 21/46 链接 overlay（session.ScanLinks 封装 + Terminal 设回）
 *   - TLoopFoldSync：S41 折叠持久化（换绑恢复 + 指纹 diff 落盘，失败静默）
 *   - TLoopStatePump：K65-K67 流尾/快照→状态条/右栏泵（turn 闩 + 优化/问询轮询）
 *   - TLoopSaveJob：R25 异步保存（写盘移出 TUI 线程；core tui.task 单飞 +
 *     单次交付；节拍在飞即 16ms 档）
 *   - LoopArbitrateTick：P7 独立仲裁（滚动/高亮欠账 16ms 优先于重试 250ms，
 *     互不覆盖；E2-T1 起第 4 参 AHighlightActive 并入 16ms 档，默认 False
 *     保既有调用零漂移）
 *
 * 分层：只依赖 session 门面 + port 窄口 + foldpersist/app.status 纯函数；
 * 不碰 workspace.git/permission/runtime 实现，不碰 render/cells/tree 内部。
 * 零拷贝：快照/overlay 数组引用透传；空闲帧零整屏 Move（TryIdleSkip 只清脏）；
 * 全量重渲后 Store 才做一次整屏拷入缓存（复用 loop 原路径）；
 * 资源异常路径完整：nil 会话/端口 fail-closed，buffer 尺寸失配回落全量重渲，
 * 缓存重建失败吞异常 fail-closed 无悬垂（nil + 不可重放，下帧全量重建）。
 * 脏/渲染语义与 t04/t07 一致：跳过只清 DirtyRows + overlay 重设（render 单入口
 * 与选区哈希单点复用仍在 session.Render 内聚）；脏全高度仍由 dirty/render 域负责。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.task,
  nextpas.core.tui.terminal,
  code888.version,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.derive,
  code888.tui.port,
  code888.tui.foldpersist,
  code888.tui.app.status,
  code888.tui.editor.recovery,   { T8.2：异步快照 worker 写盘单源 }
  code888.tui.editor.diskdiff,   { T7.4 L3c：异步盘差异计算 }
  code888.tui.runtimeport,       { T7.4 L2：blame 窄口（git 只读） }
  code888.workspace.git;         { T7.4 L2：blame 归属类型 }

type
  { S45 空闲帧缓存：上帧完整内容 + 重渲请求位 + 重放许可 + 缓存尺寸。
    TryIdleSkip 成功 = 零拷贝 + DirtyRows 清零（core DiffInto 未脏行跳过，
    t13b 空闲零整屏 Move）；TryReplay 仅判尺寸/缓存/许可（零拷贝，
    调用方走全量重渲；整屏 Move 已移除，见 t04 无整屏拷贝收敛）；
    Store = 当前帧拷入缓存 + 重放许可恒真 + 清请求位
    （Buffer 纯 cell 化后图片已进 cell/文本，无侧队列，重放安全）。 }
  TLoopRenderCache = class
  private
    FCache: TBuffer;
    FNeedRedraw: Boolean;
    FReplayWanted: Boolean;
    FCachedW: Integer;
    FCachedH: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure RequestRedraw;
    procedure SetNeedRedraw(AValue: Boolean);
    function NeedRedraw: Boolean;
    function ReplayWanted: Boolean;
    procedure CachedSize(out AW, AH: Integer);
    function CacheAssigned: Boolean;
    { LNeed 判定单源（loop.Render 原条件逐项一致；ASession=nil 则 True 重渲）。 }
    function ShouldRepaint(ASession: TuiSession; AWidth, AHeight: Integer): Boolean;
    { 空闲跳过：尺寸/许可/缓存缺失任一不满足即 False（调用方走全量重渲）；
      成功只清 ABuf.DirtyRows，零整屏 Move（t13b）。 }
    function TryIdleSkip(ABuf: TBuffer): Boolean;
    { 可重放判定：尺寸/缓存/许可齐备即 True（零拷贝；调用方走全量重渲）。
      旧整屏 Move 语义已移除（t04 无整屏拷贝收敛）；存量门测改判本语义。 }
    function TryReplay(ABuf: TBuffer): Boolean;
    { 全量重渲后调用：尺寸变化重建缓存 + 整屏拷入 + 重放许可 + 清请求位。 }
    procedure Store(ABuf: TBuffer);
  end;

  { 刀 21/46 链接 overlay：上一帧 scan 结果持有 + Terminal 回设。
    Scan 经 session 封装（loop 不直链 link 域）；样式改写在 ABuf 上，
    随缓存/diff 自然生效；hover 高亮由 session 内部决定，零额外拷贝。 }
  TLoopLinkOverlay = class
  private
    FOverlay: TTuiLinkOverlay;
  public
    function Scan(ASession: TuiSession; ABuf: TBuffer; const ATheme: TTuiTheme;
      const ARoot, AHome: string): Integer;
    procedure ApplyToTerminal(ATerm: TTerminal);
    procedure Clear;
    function Count: Integer;
    property Overlay: TTuiLinkOverlay read FOverlay;
  end;

  { S41 折叠持久化：已恢复会话 Id（每会话一次）+ 最近落盘 JSON 指纹。
    Restore = 换绑即重注家目录/工作根 + TakeFoldIds 恢复 + 基线对齐；
    Sync = 指纹 diff 命中才 SaveUiFoldState（原子写 + 失败静默由桥侧保证）。 }
  TLoopFoldSync = class
  private
    FBoundId: string;
    FSyncedJson: string;
    FTreeSyncedJson: string;
    FNavSyncedJson: string;              { T4.6 导航态 JSON 指纹 }
  public
    procedure Restore(ASession: TuiSession; AFold: IFoldPort;
      const AHome, ARoot: string; const ASnap: TSessionSnapshot);
    procedure Sync(ASession: TuiSession; AFold: IFoldPort);
    { S45b turn边界对账：指纹 diff 命中才落盘（事件驱动外一次兜底） }
    procedure SyncTree(ASession: TuiSession; ATree: ITreeFoldPort);
    property BoundSessionId: string read FBoundId;
    property SyncedJson: string read FSyncedJson;
  end;

  { K65-K67/刀 20/50 状态泵：流尾双通道 + 快照→状态条/右栏 + 辅助轮询。
    顺序与 loop 原 OnTick 一致：流 poll → 滚动/复制推进 → 尾块注入 →
    快照分支（状态/预算/工作树/turn 闩/右栏 +世代守卫）→ 命令/倒计时 →
    优化/问询 → 折叠落盘由调用方经 TLoopFoldSync 完成。
    TickInterval 仲裁留 t13b（本泵只返回 NeedRedraw，不碰调度）。 }
  TLoopStatePump = class
  private
    FWasRunning: Boolean;
    FTurnStartedAt: Double;
    FTurnEnded: Boolean;
    { P2-11 jobs 完成下降沿（收割>0 那拍置位，读走即清 → 一轮至多一次；
      与 FTurnEnded 同形：泵置位、loop 消费呈现）。 }
    FJobsDone: Boolean;
    FLastText: string;
    FLastThink: string;
    FLastPhase: TStreamPhase;
  public
    constructor Create;
    { 流尾 poll+注入（桥通道变化 → session 尾块重投影；返回是否需重渲）。 }
    function PumpStream(ASession: TuiSession; ASnapPort: ISnapshotPort): Boolean;
    { 快照分支（SetSnapshot + 折叠恢复 + 状态条/右栏 + 世代守卫；返回需重渲）。
      AUdsSock/Token 非空即面板断点行先读 daemon 跟随（P2-26；在场 daemon
      好形即覆盖本地行，余下走本地窄口；缺省空即纯本地，旧调用点零改）。
      P2-30 TCP 臂（AFollowTcp 即 TuiTcpFetchBreakpoints 同语义；
      UDS/TCP 正交（AFollowTcp 在场即 TCP 臂，余下 UDS 旧路，旧调用零改）。 }
    function PumpSnapshot(ASession: TuiSession; ASnapPort: ISnapshotPort;
      AWorkspace: IWorkspacePort; ANowSec: Double; AFold: TLoopFoldSync;
      AFoldPort: IFoldPort; const AHome, ARoot: string;
      const AUdsSock: string = ''; const AUdsToken: string = '';
      const AFollowAddr: string = ''; AFollowPort: UInt16 = 0;
      AFollowTcp: Boolean = False): Boolean;
    { 辅助泵（滚动流/复制 hint/命令段/倒计时/优化/问询；返回需重渲）。 }
    function PumpAux(ASession: TuiSession; ASnapPort: ISnapshotPort;
      ANowSec: Double): Boolean;
    { 头泵（NowSeconds + 流 + 滚动/复制 + 快照；供 loop.OnTick 一次调用；
      跟随参数与 PumpSnapshot 同语义）。 }
    function PumpHead(ASession: TuiSession; ASnapPort: ISnapshotPort;
      AWorkspace: IWorkspacePort; ANowSec: Double; AFold: TLoopFoldSync;
      AFoldPort: IFoldPort; const AHome, ARoot: string;
      const AUdsSock: string = ''; const AUdsToken: string = '';
      const AFollowAddr: string = ''; AFollowPort: UInt16 = 0;
      AFollowTcp: Boolean = False): Boolean;
    { 尾泵（命令/倒计时/优化/问询 + 折叠落盘；viewport 与 Tick 胶水留 loop）。 }
    function PumpTail(ASession: TuiSession; ASnapPort: ISnapshotPort;
      AFoldPort: IFoldPort; ANowSec: Double; AFold: TLoopFoldSync): Boolean;
    { D-UDS-L1 跟随轮询泵（UDS 短连接组一次；路由终态进 surfaces，见单元头
      口径：daemon 清错行 + 快照 queue/stale/对端取消投影（P2-36/P2-37），
      硬错置错行禁回退，本地静默清错行 + 清排队/stale（无远端即无排队，
      双 cancel latch 正交不动）；返回是否需重渲）。 }
    { AStreamOwns = 事件流长连接在场（已连或硬错闩）：跟随与错行归事件流，
      本泵只做快照刷新（urDaemon 臂照常投影 queue/stale）；本地臂不本地清零、
      硬错臂不写错行（防 5s 短拨把长连接刚写的态/错行冲掉，续传语义单源）。 }
    function PumpUdsFollow(ASession: TuiSession; const ASockPath, AToken,
      ASessionId: string; AStreamOwns: Boolean = False): Boolean;
    { P2-30 TCP 臂跟随轮询泵（与 PumpUdsFollow 同口径，唯传输为 TCP；
      AHasTcp=False 即本地零噪音（泵内判，不抛）；拒连即硬错禁回退；
      P2-36 queue/stale 投影与 UDS 同形）。 }
    function PumpTcpFollow(ASession: TuiSession; const AAddr: string;
      APort: UInt16; AHasTcp: Boolean; const AToken,
      ASessionId: string): Boolean;
    property TurnStartedAt: Double read FTurnStartedAt;
    property WasRunning: Boolean read FWasRunning;
    { turn 结束下降沿（turn 刚落回 idle 的那一拍为真，读走即清 → 一轮
      至多一次）：loop 据此重读左树只读面（当前会话元数据此刻才落盘）。
      与 TuiLatchTurnStart 同源，不另设闩。 }
    function ConsumeTurnEnded: Boolean;
    { P2-11 jobs 完成下降沿（收割>0 那拍为真，读走即清 → 一轮至多一次）：
      loop 据此经 SetCopyHint 回显完成行（与断点/jobs-list 同一条反馈
      通路，零新通道）。 }
    function ConsumeJobsDone: Boolean;
    property LastStreamText: string read FLastText;
    property LastStreamThink: string read FLastThink;
    property LastPhase: TStreamPhase read FLastPhase;
  end;

  { R25 异步保存作业：把保存的写盘段移出 TUI 线程（T2 尾项，CONTRACT §E1.5）。
    复用 core `nextpas.core.tui.task.TTaskManager`（不自建线程/队列：poll 单次
    交付 + `ShutdownAndWait` 排空语义现成；二值门 `TUI_TASK_ASYNC_REUSE=False`
    只冻结「不复用 core.async 事件环」，与本复用无关）。
    - 单飞：Busy（Start 后未交付）期间 Start 返 False，不覆盖在飞快照。
    - 快照语义：Start 期把 Path/Text 拷入本对象，worker 只读；此后编辑落 core
      增量失效，不脏读快照（飞行期本对象字段无并发写——清快照只在交付后）。
    - core 任务参数按 Move 字节拷贝（`task.pas` GetMem+Move，无引用计数），故
      参数记录**零托管字段**：这里只放 `Self`（SizeOf(Pointer)）；接口/字符串
      全留在本对象字段上，靠「飞行期只读 + 先排空后释放」保生命周期。
    - 线程契约：worker 只调 `IRunPort.FileSave`（`TRuntimeBridge` 实现 =
      无共享态的纯 core fs 原子写：随机名临时件 + fsync + rename + 目录 fsync，
      `fs.copy.pas:368-455`）；端口生命周期由 loop 保证（析构先停线再放端口）。
    - 交付一次：Pump 取回 core 结果（tsCompleted→True；tsFailed/tsCancelled→
      False 带 note），取后清快照；WaitDone = 轮询到交付（退出前用；core
      `ShutdownAndWait` 保证已启动的写盘跑完，不撕目标文件）。 }
  TLoopSaveJob = class
  private
    FManager: TTaskManager;
    FId: TTaskId;
    FPath: string;
    FText: string;
    FPort: IRunPort;
    procedure ClearSnapshot;
  public
    constructor Create;
    destructor Destroy; override;
    { 起存：Busy/端口缺席即 False（ANote 出因，不静默）；成功即快照并入队。 }
    function Start(const APath, AText: string; const APort: IRunPort;
      out ANote: string): Boolean;
    function Busy: Boolean;
    { 完成交付缝（单次；未完成/无在飞即 False）。 }
    function Pump(out AOk: Boolean; out ANote: string): Boolean;
    { 退出前排空：轮询至交付（1ms 量子；写盘跑完即回）。 }
    function WaitDone(out AOk: Boolean; out ANote: string): Boolean;
    { 停线：core `ShutdownAndWait`（在飞写盘跑完才返回）+ 清快照。 }
    procedure Shutdown;
  end;

  { T8.2：崩溃恢复快照的异步 worker。1MiB 同步写实测 65~87ms，每 2s 一拍
    会卡一次输入；本类把写盘移出 UI 线程，主线程只投递。
    契约与 TLoopSaveJob 同形：参数记录零托管字段（只放 Self 指针），字符串/
    记录全留本对象字段，靠「飞行期只读 + 先排空后释放」保生命周期；
    `EditorRecoverySave` 内部是 core 原子写（temp+fsync+rename），崩溃不半写。
    交付一次：Pump 取回结果；WaitDone 退出前排空；Shutdown = ShutdownAndWait。 }
  TRecoverySaveJob = class
  private
    FManager: TTaskManager;
    FId: TTaskId;
    FDir: string;
    FRec: TEditorRecoveryRecord;
    procedure ClearSnapshot;
  public
    constructor Create;
    destructor Destroy; override;
    { 投递一拍：Busy 即 False（不覆盖在飞快照）；成功即快照并入队。 }
    function Start(const ADir: string;
      const ARec: TEditorRecoveryRecord): Boolean;
    function Busy: Boolean;
    { 完成交付缝（单次；未完成/无在飞即 False）。 }
    function Pump(out AOk: Boolean; out ANote: string): Boolean;
    { 退出前排空：轮询至交付（1ms 量子；写盘跑完即回）。 }
    function WaitDone(out AOk: Boolean; out ANote: string): Boolean;
    { 停线：core `ShutdownAndWait`（在飞写盘跑完才返回）+ 清快照。 }
    procedure Shutdown;
  end;

  { T7.4 L2：单行 blame 异步作业。libgit2 全文件归属实测 1~2.4s，必须
    移出 UI 线程；契约与 TLoopSaveJob 同形（参数只放 Self 指针，字符串/
    结果字段留本对象，飞行期只读 + 先排空后释放）。结果用 FReady 做
    release/acquire（worker 写完 InterlockedExchange 置 1）。
    - 单飞：Busy 期间 Start 返 False。
    - 交付一次：Pump 取回结果（tsCompleted + FReady）。
    - Shutdown = ShutdownAndWait（在飞 blame 跑完才返回）。 }
  TLoopBlameJob = class
  private
    FManager: TTaskManager;
    FId: TTaskId;
    FPath: string;
    FLine: Integer;
    FOk: Boolean;
    FInfo: TGitBlameLineInfo;
    FReady: LongInt;
    procedure ClearSnapshot;
  public
    constructor Create;
    destructor Destroy; override;
    function Start(const APath: string; ALine: Integer): Boolean;
    function Busy: Boolean;
    function Pump(out AOk: Boolean; out AInfo: TGitBlameLineInfo): Boolean;
    function WaitDone(out AOk: Boolean; out AInfo: TGitBlameLineInfo): Boolean;
    procedure Shutdown;
  end;

  { T7.4 L3c：磁盘 vs 缓冲区 diff 的异步计算。Myers 实测 50k 行/1000 处改动
    1.3s，同步会冻 UI；本作业把补丁与本地改动区间算在 worker，UI 只做投递/
    交付。契约与 TLoopSaveJob 同形：单飞、参数只放 Self、字符串留本对象、
    ShutdownAndWait 排空、FReady release/acquire。 }
  TLoopDiskDiffJob = class
  private
    FManager: TTaskManager;
    FId: TTaskId;
    FPath: string;
    FBuffer: string;
    FDisk: string;
    FBase: string;
    FAutoSafe: Boolean;
    FPatch: string;
    FRanges: TEditorLineRangeArray;
    FOk: Boolean;
    FReady: LongInt;
    procedure ClearSnapshot;
  public
    constructor Create;
    destructor Destroy; override;
    function Start(const APath, ABuffer, ADisk, ABase: string;
      AAutoSafe: Boolean): Boolean;
    function Busy: Boolean;
    function Pump(out AOk: Boolean; out APatch: string;
      out ARanges: TEditorLineRangeArray): Boolean;
    function WaitDone(out AOk: Boolean; out APatch: string;
      out ARanges: TEditorLineRangeArray): Boolean;
    procedure Shutdown;
  end;

  { P7 独立仲裁：滚动 16ms 优先于重试 250ms；单点赋值互不覆盖。
    双活取 16；单活取对应值；双闲且当前为 16/250 则回 -1（自动），
    否则保持原值（他方节拍/自定义不误清）。纯函数可独立测试。 }
  { E2-T1：第 4 参 AHighlightActive = 编辑页高亮欠账（升级面在场 ∧ 前沿未到
    末行），与滚动并进 16ms 档——升级分片推进按帧节拍走，欠账清完即回落；
    默认 False = 既有调用逐字节同前（CONTRACT §E1.5 节拍仲裁）。
    R25：第 5 参 ASaveActive = 保存作业在飞（`TLoopSaveJob.Busy`）；在飞即
    16ms 档，完成结果下一拍即交付（不等 250ms 重试档 / 2000ms 空闲闸——
    保存耗时虽短，空闲闸下「保存中→已保存」会拖到秒级才可见）。 }
  function LoopArbitrateTick(AScrollActive, ARetryActive: Boolean;
    ACurrentMs: Integer; AHighlightActive: Boolean = False;
    ASaveActive: Boolean = False): Integer;
  { P2-26 面板跟随取数缝（纯取数 + 行文；门测直测缺席面；daemon 好形
    路径由 slash 分支同源函数覆盖，见 P2-24）。 }
  function LoopBpFollowNote(const ASockPath, AToken, ASessionId: string;
    out ANote: string): Boolean;
  { P2-36 跟随 queue 快照应用缝（零 IO，门测直测面；daemon 快照同形
    `queue{position,waitMs}` + `stale` 经 `TuiUdsParseFollowQueue` 投影到
    会话写点（`SetFollowQueue` + `SetFollowStale`）：解析失败/空帧/nil
    即 False 不触会话；`SetFollowQueue` 钳位保证 idle 形（position<=0）
    即清排队；排队变化（位/等待任一不等）即 True（调用方重渲），
    纯 stale 翻转只写态不求重渲（沿 D-UDS-L1 旧口径“stale 照清无错
    即 False”，live 门 `dw pump daemon clean no redraw`  pin 住）；
    P2-37 起附带对端取消投影（`cancel{cancelled}` → `NotePeerCancel`/
    `ClearPeerCancelNote`：daemon 侧取消恒视为对端；`by` 只定真伪
    不上行文，行文由 `SessionViewCancelAttributionText(True)` 单源；
    对端位翻转同样求重渲（新注记进状态条）；`canCancel` 无会话槽位
    不消费）。 }
  function LoopFollowQueueApply(ASession: TuiSession;
    const ASnapJson: string): Boolean;
  { P2-36 跟随清零缝（零 IO；无远端即无排队：空路径/本地回退/无快照时
    经 `ClearFollow` 清排队/stale；排队变化即 True（调用方重渲），
    纯 stale 清零只写态不求重渲（与 `LoopFollowQueueApply` 同口径）；
    双 cancel latch 与错行正交不动（P2-37 对端 latch 同理）。 }
  function LoopFollowClear(ASession: TuiSession): Boolean;
  { P2-30 TCP 臂面板跟随取数缝（与 LoopBpFollowNote 同语义，唯传输为 TCP；
    AHasTcp=False 即 False 走本地；拒连即 False 走本地（面板是状态面
    非命令面，硬错不断行——与 UDS 同口径；命令面分支仍错行禁回退）。 }
  function LoopBpFollowTcpNote(const AAddr: string; APort: UInt16;
    AHasTcp: Boolean; const AToken, ASessionId: string;
    out ANote: string): Boolean;

type
  { T2 resize 记因：evResize 自愈语义保持（窄宽 CellAt=nil 按不等处理，
    见 render RowTextEquals），但错误不再静默吞掉——最近一次异常的原因
    与尺寸记入 TLoopResizeNote（值语义，loop 持有，探针只读）。
    LoopResizeIsNarrow = 极窄宽自愈判定（宽 < 2 即走自愈路径，不抛）；
    LoopRecordResizeError = 异常落账（空原因 fail-closed 不覆盖旧账）。 }
  TLoopResizeNote = record
    Noted: Boolean;
    Width: Integer;
    Height: Integer;
    Reason: string;
    { T12 resize 合并锚点（ms，TApp.ElapsedMs 时钟；记因路径不动它，
      合并路径由 LoopResizeCoalesce 维护；Default 即 0）。 }
    AtMs: QWord;
  end;

  function LoopResizeIsNarrow(AWidth: Integer): Boolean;
  procedure LoopRecordResizeError(var ANote: TLoopResizeNote;
    AWidth, AHeight: Integer; const AReason: string);
  function LoopResizeNoteText(const ANote: TLoopResizeNote): string;
  { T12 resize 16ms 合并（纯函数；窗单源 CODE888_TUI_RESIZE_MERGE_MS）：
    - 无 pending：建锚（APending:=ANew，AtMs:=ANowMs，AHasPending:=True），
      返 False=放行（调用方直渲 ANew）。
    - 有 pending 且窗内（ANowMs-APending.AtMs < 16ms）：取最新尺寸
      （APending:=ANew，AtMs 滑动到 ANowMs），返 True=吞掉（调用方只记
      pending 不 UpdateViewport）。
    - 有 pending 且窗外：APending 保持旧值（供调用方先冲旧 pending），
      返 False=放行（调用方冲旧、渲新、重建锚）。
    慢 tick 下多帧事件天然合并为最新一帧（降级，不补帧）。 }
  function LoopResizeCoalesce(var APending: TLoopResizeNote;
    var AHasPending: Boolean; const ANew: TLoopResizeNote;
    ANowMs: QWord): Boolean;

  { R836 run 请求节拍踢一程（纯判定，单测直驱）：窗内 True = 本 tick 用流
    节拍，窗过期 False（调用方清零锚）。0 = 未踢。单源
    CODE888_TUI_TURN_KICK_MS（version 常量）。 }
  function LoopTurnKickActive(AUntilMs, ANowMs: QWord): Boolean;

  { G23 通知纯面（事件触发、零帧成本：只在 turn 边界/显式开时由调用方
    组装一次输出字节，不进每帧 tick；默认关，本单元只给纯函数）。
    借 codex terminal_title.rs：OSC 0 + BEL 收尾 + 不可信文本消毒 +
    240 字截断；tmux 下 DCS 透传包裹（ESC 内转义，见 TuiTermDoctorTmuxHint
    的 allow-passthrough 前置）；BEL 失焦才响（grok 未知终端 fail-closed
    保守姿态；聚焦态/未启用一律静默）。 }
function LoopNotifySanitizeTitle(const ATitle: string): string;
function LoopNotifyTitleSeq(const ATitle: string; ATmux: Boolean): string;
function LoopNotifyBelGated(AEnabled, AFocused: Boolean): Boolean;

  { U3 启动消毒纯面（首帧前一次性判定，启动后不再调用；对照 grok
    event_loop filter_startup_typeahead，借截断一则）。
    LoopFilterStartupTypeahead = 应丢弃的前缀长度：首个 Esc 起至尾全计
    丢弃（残留半序列与粘连后字节同属启动竞态）；无 Esc 即 0，正常输入
    零丢弃。LoopIsNoiseSeq = CSI/X10/XT 噪声判定（下表前缀 + t 收尾）。 }
  function LoopFilterStartupTypeahead(const ABytes: array of Byte): Integer;
  function LoopIsNoiseSeq(const ASeq: array of Byte): Boolean;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.tui.app.base,
  nextpas.core.time,
  code888.runtime.breakpoint,
  code888.tui.app,
  code888.tui.udssnap;

{ ── TLoopRenderCache ── }

constructor TLoopRenderCache.Create;
begin
  inherited Create;
  FCache := nil;
  FNeedRedraw := False;
  FReplayWanted := False;
  FCachedW := 0;
  FCachedH := 0;
end;

destructor TLoopRenderCache.Destroy;
begin
  FCache.Free;
  inherited Destroy;
end;

procedure TLoopRenderCache.RequestRedraw;
begin
  FNeedRedraw := True;
end;

procedure TLoopRenderCache.SetNeedRedraw(AValue: Boolean);
begin
  FNeedRedraw := AValue;
end;

function TLoopRenderCache.NeedRedraw: Boolean;
begin
  Result := FNeedRedraw;
end;

function TLoopRenderCache.ReplayWanted: Boolean;
begin
  Result := FReplayWanted;
end;

procedure TLoopRenderCache.CachedSize(out AW, AH: Integer);
begin
  AW := FCachedW;
  AH := FCachedH;
end;

function TLoopRenderCache.CacheAssigned: Boolean;
begin
  Result := FCache <> nil;
end;

function TLoopRenderCache.ShouldRepaint(ASession: TuiSession;
  AWidth, AHeight: Integer): Boolean;
begin
  if ASession = nil then
    Exit(True);
  Result := FNeedRedraw or
    TuiTurnActive(ASession.State.Status.State) or
    ASession.NeedsAnimationFrame or
    ASession.ScrollStreamActive or
    (FCache = nil) or (not FReplayWanted) or
    (FCache.Width <> AWidth) or (FCache.Height <> AHeight);
end;

function TLoopRenderCache.TryIdleSkip(ABuf: TBuffer): Boolean;
begin
  Result := False;
  if (ABuf = nil) or (FCache = nil) or (not FReplayWanted) then
    Exit;
  if (FCache.Width <> ABuf.Width) or (FCache.Height <> ABuf.Height) then
    Exit;
  { S45 基线保护（smoke round5 回归）：空闲跳过仍走 core EndFrame 的
    FPrev 交换；若留 Reset 毒丸，基线被毒化，后续行跳过（t04 LSame +
    空行空真）对比毒丸恒等 → overlay 露出区永不下发清除，残影。
    此处沿用 913fe9d 原语义整屏回拷上帧真值 + 行脏清零 → DiffInto
    零补丁零输出；09-16 t04 为省一次 memmove 移除回拷即引入残影，
    实测该拷贝约 150KB（40x120 cell），相对 200ms 空闲 tick 可忽略，
    bench-check / check-idle-cpu 双门复核。 }
  if (ABuf.ContentPtr = nil) or (FCache.ContentPtr = nil) then
    Exit;
  if (ABuf.Length_ <= 0) or (FCache.Length_ <> ABuf.Length_) then
    Exit;
  Move(FCache.ContentPtr^, ABuf.ContentPtr^,
    ABuf.Length_ * SizeOf(TCell));
  ABuf.DirtyRows := 0;
  Result := True;
end;

function TLoopRenderCache.TryReplay(ABuf: TBuffer): Boolean;
begin
  Result := False;
  if (ABuf = nil) or (FCache = nil) or (not FReplayWanted) then
    Exit;
  if (FCache.Width <> ABuf.Width) or (FCache.Height <> ABuf.Height) then
    Exit;
  { t04 收敛：零拷贝判定，不做整屏 Move；调用方走全量重渲。 }
  Result := True;
end;

procedure TLoopRenderCache.Store(ABuf: TBuffer);
var
  LNew: TBuffer;
begin
  if ABuf = nil then
    Exit;
  FCachedW := Integer(ABuf.Width);
  FCachedH := Integer(ABuf.Height);
  FNeedRedraw := False;
  if (FCache = nil) or (FCache.Width <> ABuf.Width) or
     (FCache.Height <> ABuf.Height) then
  begin
    LNew := nil;
    try
      LNew := TBuffer.CreateEmpty(ABuf.Area);
    except
      LNew := nil;
    end;
    if LNew = nil then
    begin
      try
        FCache.Free;
      except
      end;
      FCache := nil;
      FReplayWanted := False;
      Exit;
    end;
    try
      FCache.Free;
    except
    end;
    FCache := LNew;
  end;
  if (FCache = nil) or (FCache.ContentPtr = nil) or
     (ABuf.ContentPtr = nil) then
    Exit;
  if (ABuf.Length_ <= 0) or (FCache.Length_ <> ABuf.Length_) then
    Exit;
  Move(ABuf.ContentPtr^, FCache.ContentPtr^,
    ABuf.Length_ * SizeOf(TCell));
  { core 放置队列已迁出（图片为半块 cell，直写进 Content，无需重传门控）——
    重放恒许可；kitty 原生直传待 P5 回接后重议。 }
  FReplayWanted := True;
end;

{ ── TLoopSaveJob（R25 异步保存） ── }

const
  { 作业级行文（Start 未起存的原因；随 out 参数回给 loop 灌会话状态机）。
    空 note 不许出现：起存失败必带因（与 §E1.6「失败不静默」同口径）。 }
  kLoopSaveBusyNote = '保存未执行：上一次保存尚未完成';
  kLoopSaveStartNote = '保存未执行：保存线程未启动';
  { core 任务名（仅调试/异常前缀用；kernel 侧不带用户行文）。 }
  kLoopSaveJobName = 'tui.save';

{ R25 保存 worker（core 任务函数；参数 = 本对象指针，见接口注）。
  只读本对象快照字段 + 调窄口；失败带端口 note。 }
function LoopSaveJobRun(const Ctx: TTaskContext): TTaskResult;
var
  LJob: TLoopSaveJob;
  LNote: string;
begin
  Result.Data := nil;
  Result.DataSize := 0;
  Result.Error := '';
  Result.Status := nextpas.core.tui.app.base.tsFailed;
  if (Ctx.Param = nil) or (Ctx.ParamSize < SizeOf(Pointer)) then
  begin
    Result.Error := kLoopSaveStartNote;
    Exit;
  end;
  LJob := TLoopSaveJob(PPointer(Ctx.Param)^);
  LNote := '';
  if LJob.FPort.FileSave(LJob.FPath, LJob.FText, LNote) then
    Result.Status := nextpas.core.tui.app.base.tsCompleted
  else
    Result.Error := LNote;
end;

constructor TLoopSaveJob.Create;
begin
  inherited Create;
  FManager := TTaskManager.Create;
  FId := 0;
  FPath := '';
  FText := '';
  FPort := nil;
end;

destructor TLoopSaveJob.Destroy;
begin
  Shutdown;
  FManager.Free;
  inherited Destroy;
end;

{ T8.2：异步快照 worker（core 任务函数；参数 = 本对象指针）。 }
function RecoverySaveJobRun(const Ctx: TTaskContext): TTaskResult;
var
  LJob: TRecoverySaveJob;
begin
  Result.Data := nil;
  Result.DataSize := 0;
  Result.Error := '';
  Result.Status := nextpas.core.tui.app.base.tsFailed;
  if (Ctx.Param = nil) or (Ctx.ParamSize < SizeOf(Pointer)) then
  begin
    Result.Error := '快照写盘未执行：线程未启动';
    Exit;
  end;
  LJob := TRecoverySaveJob(PPointer(Ctx.Param)^);
  if EditorRecoverySave(LJob.FDir, LJob.FRec) then
    Result.Status := nextpas.core.tui.app.base.tsCompleted
  else
    Result.Error := '快照写盘失败（下拍重试）';
end;

constructor TRecoverySaveJob.Create;
begin
  inherited Create;
  FManager := TTaskManager.Create;
  FId := 0;
  FDir := '';
  FRec := Default(TEditorRecoveryRecord);
end;

destructor TRecoverySaveJob.Destroy;
begin
  Shutdown;
  FManager.Free;
  inherited Destroy;
end;

procedure TRecoverySaveJob.ClearSnapshot;
begin
  FDir := '';
  FRec := Default(TEditorRecoveryRecord);
end;

function TRecoverySaveJob.Start(const ADir: string;
  const ARec: TEditorRecoveryRecord): Boolean;
var
  LSelf: TRecoverySaveJob;
begin
  Result := False;
  if FId <> 0 then
    Exit;                              { 在飞：丢弃本拍，不覆盖 }
  if ADir = '' then
    Exit;
  FDir := ADir;
  FRec := ARec;
  LSelf := Self;
  FId := FManager.Spawn(MakeSpec(@RecoverySaveJobRun, @LSelf, SizeOf(LSelf),
    'tui.recovery'));
  if FId = 0 then
  begin
    ClearSnapshot;
    Exit;
  end;
  Result := True;
end;

function TRecoverySaveJob.Busy: Boolean;
begin
  Result := FId <> 0;
end;

function TRecoverySaveJob.Pump(out AOk: Boolean; out ANote: string): Boolean;
var
  LRes: TTaskResult;
begin
  Result := False;
  AOk := False;
  ANote := '';
  if FId = 0 then
    Exit;
  if not FManager.Poll(FId, LRes) then
    Exit;
  try
    AOk := LRes.Status = nextpas.core.tui.app.base.tsCompleted;
    ANote := LRes.Error;
  finally
    LRes.Release;
  end;
  FId := 0;
  ClearSnapshot;
  Result := True;
end;

function TRecoverySaveJob.WaitDone(out AOk: Boolean; out ANote: string): Boolean;
begin
  Result := False;
  AOk := False;
  ANote := '';
  if FId = 0 then
    Exit;
  while not Pump(AOk, ANote) do
    MsSleep(1);
  Result := True;
end;

procedure TRecoverySaveJob.Shutdown;
begin
  if FManager = nil then
    Exit;
  FManager.ShutdownAndWait;
  FId := 0;
  ClearSnapshot;
end;

function DiskDiffJobRun(const Ctx: TTaskContext): TTaskResult;
var
  LJob: TLoopDiskDiffJob;
begin
  Result.Data := nil;
  Result.DataSize := 0;
  Result.Error := '';
  Result.Status := nextpas.core.tui.app.base.tsFailed;
  if (Ctx.Param = nil) or (Ctx.ParamSize < SizeOf(Pointer)) then
  begin
    Result.Error := 'diff 未执行：线程未启动';
    Exit;
  end;
  LJob := TLoopDiskDiffJob(PPointer(Ctx.Param)^);
  try
    LJob.FPatch := EditorDiskDiffPatch(LJob.FPath, LJob.FBuffer,
      LJob.FDisk, 3);
    if LJob.FAutoSafe and (LJob.FPatch <> '') then
      LJob.FRanges := EditorLocalChangeRanges(LJob.FBase, LJob.FBuffer)
    else
      LJob.FRanges := nil;
    LJob.FOk := True;
  except
    LJob.FOk := False;
    LJob.FPatch := '';
    LJob.FRanges := nil;
  end;
  InterlockedExchange(LJob.FReady, 1);
  if LJob.FOk then
    Result.Status := nextpas.core.tui.app.base.tsCompleted
  else
    Result.Error := 'diff unavailable';
end;

constructor TLoopDiskDiffJob.Create;
begin
  inherited Create;
  FManager := TTaskManager.Create;
  FId := 0;
  ClearSnapshot;
end;

destructor TLoopDiskDiffJob.Destroy;
begin
  Shutdown;
  FManager.Free;
  inherited Destroy;
end;

procedure TLoopDiskDiffJob.ClearSnapshot;
begin
  FPath := '';
  FBuffer := '';
  FDisk := '';
  FBase := '';
  FAutoSafe := False;
  FPatch := '';
  FRanges := nil;
  FOk := False;
  FReady := 0;
end;

function TLoopDiskDiffJob.Start(const APath, ABuffer, ADisk, ABase: string;
  AAutoSafe: Boolean): Boolean;
var
  LSelf: TLoopDiskDiffJob;
begin
  Result := False;
  if FId <> 0 then
    Exit;
  if APath = '' then
    Exit;
  FPath := APath;
  FBuffer := ABuffer;
  FDisk := ADisk;
  FBase := ABase;
  FAutoSafe := AAutoSafe;
  FPatch := '';
  FRanges := nil;
  FOk := False;
  InterlockedExchange(FReady, 0);
  LSelf := Self;
  FId := FManager.Spawn(MakeSpec(@DiskDiffJobRun, @LSelf, SizeOf(LSelf),
    'tui.diskdiff'));
  if FId = 0 then
  begin
    ClearSnapshot;
    Exit;
  end;
  Result := True;
end;

function TLoopDiskDiffJob.Busy: Boolean;
begin
  Result := FId <> 0;
end;

function TLoopDiskDiffJob.Pump(out AOk: Boolean; out APatch: string;
  out ARanges: TEditorLineRangeArray): Boolean;
var
  LRes: TTaskResult;
begin
  Result := False;
  AOk := False;
  APatch := '';
  ARanges := nil;
  if FId = 0 then
    Exit;
  if not FManager.Poll(FId, LRes) then
    Exit;
  try
    AOk := (LRes.Status = nextpas.core.tui.app.base.tsCompleted) and
      (InterlockedCompareExchange(FReady, 0, 0) <> 0) and FOk;
    if AOk then
    begin
      APatch := FPatch;
      ARanges := FRanges;
    end;
  finally
    LRes.Release;
  end;
  FId := 0;
  ClearSnapshot;
  Result := True;
end;

function TLoopDiskDiffJob.WaitDone(out AOk: Boolean; out APatch: string;
  out ARanges: TEditorLineRangeArray): Boolean;
begin
  Result := False;
  AOk := False;
  APatch := '';
  ARanges := nil;
  if FId = 0 then
    Exit;
  while not Pump(AOk, APatch, ARanges) do
    MsSleep(1);
  Result := True;
end;

procedure TLoopDiskDiffJob.Shutdown;
begin
  if FManager = nil then
    Exit;
  FManager.ShutdownAndWait;
  FId := 0;
  ClearSnapshot;
end;

function BlameJobRun(const Ctx: TTaskContext): TTaskResult;
var
  LJob: TLoopBlameJob;
begin
  Result.Data := nil;
  Result.DataSize := 0;
  Result.Error := '';
  Result.Status := nextpas.core.tui.app.base.tsFailed;
  if (Ctx.Param = nil) or (Ctx.ParamSize < SizeOf(Pointer)) then
  begin
    Result.Error := 'blame 未执行：线程未启动';
    Exit;
  end;
  LJob := TLoopBlameJob(PPointer(Ctx.Param)^);
  LJob.FOk := TuiEditorGitBlameLine(LJob.FPath, LJob.FLine, LJob.FInfo);
  InterlockedExchange(LJob.FReady, 1);
  if LJob.FOk then
    Result.Status := nextpas.core.tui.app.base.tsCompleted
  else
    Result.Error := 'blame unavailable';
end;

constructor TLoopBlameJob.Create;
begin
  inherited Create;
  FManager := TTaskManager.Create;
  FId := 0;
  ClearSnapshot;
end;

destructor TLoopBlameJob.Destroy;
begin
  Shutdown;
  FManager.Free;
  inherited Destroy;
end;

procedure TLoopBlameJob.ClearSnapshot;
begin
  FPath := '';
  FLine := 0;
  FOk := False;
  FInfo := Default(TGitBlameLineInfo);
  FReady := 0;
end;

function TLoopBlameJob.Start(const APath: string; ALine: Integer): Boolean;
var
  LSelf: TLoopBlameJob;
begin
  Result := False;
  if FId <> 0 then
    Exit;
  if (APath = '') or (ALine <= 0) then
    Exit;
  FPath := APath;
  FLine := ALine;
  FOk := False;
  FInfo := Default(TGitBlameLineInfo);
  InterlockedExchange(FReady, 0);
  LSelf := Self;
  FId := FManager.Spawn(MakeSpec(@BlameJobRun, @LSelf, SizeOf(LSelf),
    'tui.blame'));
  if FId = 0 then
  begin
    ClearSnapshot;
    Exit;
  end;
  Result := True;
end;

function TLoopBlameJob.Busy: Boolean;
begin
  Result := FId <> 0;
end;

function TLoopBlameJob.Pump(out AOk: Boolean;
  out AInfo: TGitBlameLineInfo): Boolean;
var
  LRes: TTaskResult;
begin
  Result := False;
  AOk := False;
  AInfo := Default(TGitBlameLineInfo);
  if FId = 0 then
    Exit;
  if not FManager.Poll(FId, LRes) then
    Exit;
  try
    AOk := (LRes.Status = nextpas.core.tui.app.base.tsCompleted) and
      (InterlockedCompareExchange(FReady, 0, 0) <> 0) and FOk;
    if AOk then
      AInfo := FInfo;
  finally
    LRes.Release;
  end;
  FId := 0;
  ClearSnapshot;
  Result := True;
end;

function TLoopBlameJob.WaitDone(out AOk: Boolean;
  out AInfo: TGitBlameLineInfo): Boolean;
begin
  Result := False;
  AOk := False;
  AInfo := Default(TGitBlameLineInfo);
  if FId = 0 then
    Exit;
  while not Pump(AOk, AInfo) do
    MsSleep(1);
  Result := True;
end;

procedure TLoopBlameJob.Shutdown;
begin
  if FManager = nil then
    Exit;
  FManager.ShutdownAndWait;
  FId := 0;
  ClearSnapshot;
end;

procedure TLoopSaveJob.ClearSnapshot;
begin
  FPath := '';
  FText := '';
  FPort := nil;
end;

function TLoopSaveJob.Busy: Boolean;
begin
  Result := FId <> 0;
end;

function TLoopSaveJob.Start(const APath, AText: string; const APort: IRunPort;
  out ANote: string): Boolean;
var
  LSelf: TLoopSaveJob;
begin
  Result := False;
  ANote := '';
  if FId <> 0 then
  begin
    ANote := kLoopSaveBusyNote;
    Exit;
  end;
  if APort = nil then
  begin
    ANote := kLoopSaveStartNote;
    Exit;
  end;
  FPath := APath;
  FText := AText;
  FPort := APort;
  LSelf := Self;
  FId := FManager.Spawn(MakeSpec(@LoopSaveJobRun, @LSelf, SizeOf(LSelf),
    kLoopSaveJobName));
  if FId = 0 then
  begin
    { 关停窗/线程不可起：快照不留在对象上（避免与下次 Start 的脏读口径含糊）。 }
    ClearSnapshot;
    ANote := kLoopSaveStartNote;
    Exit;
  end;
  Result := True;
end;

function TLoopSaveJob.Pump(out AOk: Boolean; out ANote: string): Boolean;
var
  LRes: TTaskResult;
begin
  Result := False;
  AOk := False;
  ANote := '';
  if FId = 0 then
    Exit;
  if not FManager.Poll(FId, LRes) then
    Exit;
  try
    AOk := LRes.Status = nextpas.core.tui.app.base.tsCompleted;
    ANote := LRes.Error;
  finally
    LRes.Release;
  end;
  FId := 0;
  ClearSnapshot;
  Result := True;
end;

function TLoopSaveJob.WaitDone(out AOk: Boolean; out ANote: string): Boolean;
begin
  Result := False;
  AOk := False;
  ANote := '';
  if FId = 0 then
    Exit;
  while not Pump(AOk, ANote) do
    MsSleep(1);
  Result := True;
end;

procedure TLoopSaveJob.Shutdown;
begin
  if FManager = nil then
    Exit;
  FManager.ShutdownAndWait;
  FId := 0;
  ClearSnapshot;
end;

function LoopArbitrateTick(AScrollActive, ARetryActive: Boolean;
  ACurrentMs: Integer; AHighlightActive: Boolean = False;
  ASaveActive: Boolean = False): Integer;
begin
  if AScrollActive or AHighlightActive or ASaveActive then
    Exit(CODE888_TUI_TICK_STREAM_MS);
  if ARetryActive then
    Exit(CODE888_TUI_TICK_RETRY_MS);
  if (ACurrentMs = CODE888_TUI_TICK_STREAM_MS) or
     (ACurrentMs = CODE888_TUI_TICK_RETRY_MS) then
    Exit(-1);
  Result := ACurrentMs;
end;

{ T2：极窄宽（<2 列）走自愈路径——render 侧 CellAt=nil 按不等处理，
  loop 侧不视为错误，不记账。 }
function LoopResizeIsNarrow(AWidth: Integer): Boolean;
begin
  Result := AWidth < 2;
end;

procedure LoopRecordResizeError(var ANote: TLoopResizeNote;
  AWidth, AHeight: Integer; const AReason: string);
begin
  if AReason = '' then
    Exit;
  ANote.Noted := True;
  ANote.Width := AWidth;
  ANote.Height := AHeight;
  ANote.Reason := AReason;
end;

function LoopResizeNoteText(const ANote: TLoopResizeNote): string;
begin
  if not ANote.Noted then
    Exit('');
  Result := 'resize ' + IntToStr(ANote.Width) + 'x' +
    IntToStr(ANote.Height) + ': ' + ANote.Reason;
end;

function LoopResizeCoalesce(var APending: TLoopResizeNote;
  var AHasPending: Boolean; const ANew: TLoopResizeNote;
  ANowMs: QWord): Boolean;
begin
  if not AHasPending then
  begin
    APending := ANew;
    APending.AtMs := ANowMs;
    AHasPending := True;
    Exit(False);
  end;
  if (ANowMs - APending.AtMs) < QWord(CODE888_TUI_RESIZE_MERGE_MS) then
  begin
    APending := ANew;
    APending.AtMs := ANowMs;
    Exit(True);
  end;
  Result := False;
end;

function LoopTurnKickActive(AUntilMs, ANowMs: QWord): Boolean;
begin
  Result := (AUntilMs > 0) and (ANowMs < AUntilMs);
end;

{ ── G23 通知纯面 ── }

const
  { codex MAX_TERMINAL_TITLE_CHARS 对等：可见字符上限 240。 }
  LoopNotifyTitleMax = 240;

function LoopNotifySanitizeTitle(const ATitle: string): string;
var
  I, LKept: Integer;
  C: Char;
  LSpace: Boolean;
begin
  Result := '';
  LKept := 0;
  LSpace := True;
  for I := 1 to System.Length(ATitle) do
  begin
    if LKept >= LoopNotifyTitleMax then
      Break;
    C := ATitle[I];
    { 控制字符/BEL/ESC 丢弃（防 OSC 截断整形）；空白折单空格且禁首空格。 }
    if (C <= #31) or (C = #127) then
    begin
      if (C = #9) or (C = #10) or (C = #13) then
        if not LSpace then
        begin
          Result := Result + ' ';
          Inc(LKept);
          LSpace := True;
        end;
      Continue;
    end;
    if C = ' ' then
    begin
      if not LSpace then
      begin
        Result := Result + ' ';
        Inc(LKept);
        LSpace := True;
      end;
      Continue;
    end;
    Result := Result + C;
    Inc(LKept);
    LSpace := False;
  end;
  { 尾空格全回吐（消毒即空 → 调用方判 no-op，不清旧标题）。 }
  while (Result <> '') and (Result[System.Length(Result)] = ' ') do
    System.SetLength(Result, System.Length(Result) - 1);
end;

function LoopNotifyTitleSeq(const ATitle: string; ATmux: Boolean): string;
var
  LClean: string;
begin
  Result := '';
  LClean := LoopNotifySanitizeTitle(ATitle);
  if LClean = '' then
    Exit;
  if ATmux then
    { DCS 透传：内层 ESC 双写转义，外层 ESC \ 收尾（allow-passthrough 前置）。 }
    Result := #27'Ptmux;' + #27#27']0;' + LClean + #7 + #27'\'
  else
    Result := #27']0;' + LClean + #7;
end;

function LoopNotifyBelGated(AEnabled, AFocused: Boolean): Boolean;
begin
  Result := AEnabled and (not AFocused);
end;

{ ── U3 启动消毒（生产调用：loop.pas evKey 首键窗 + evPaste 窗；
   已接线见 docs/tui/U3-U6-resilience.md §2 与 ROADMAP U3 行） ── }

const
  { 噪声小表：X10 鼠标 ESC [ M / SGR 鼠标 ESC [ < / XTWINOPS 收尾 't'。
    CSI 噪声全以 ESC [ 开头；SGR 合法序列（…m 收尾）不在此表。 }
  LoopNoiseX10: array[0..2] of Byte = (27, 91, 77);
  LoopNoiseSgrMouse: array[0..2] of Byte = (27, 91, 60);
  LoopNoiseXtTerm: Byte = 116;

function LoopFilterStartupTypeahead(const ABytes: array of Byte): Integer;
var
  N, I: Integer;
begin
  N := System.Length(ABytes);
  for I := 0 to N - 1 do
    if ABytes[I] = 27 then
      Exit(N - I);
  Result := 0;
end;

function LoopIsNoiseSeq(const ASeq: array of Byte): Boolean;
var
  N: Integer;
begin
  Result := False;
  N := System.Length(ASeq);
  if N < 3 then
    Exit;
  if (ASeq[0] <> 27) or (ASeq[1] <> 91) then
    Exit;
  if (ASeq[2] = LoopNoiseX10[2]) or (ASeq[2] = LoopNoiseSgrMouse[2]) then
    Exit(True);
  { XTWINOPS 窗操作（8;…t / 18t / 20t）：数字起 t 收；t 收尾防 SGR 误伤。 }
  if (N >= 4) and (ASeq[2] >= Ord('0')) and (ASeq[2] <= Ord('9')) and
     (ASeq[N - 1] = LoopNoiseXtTerm) then
    Exit(True);
end;

{ ── TLoopLinkOverlay ── }

function TLoopLinkOverlay.Scan(ASession: TuiSession; ABuf: TBuffer;
  const ATheme: TTuiTheme; const ARoot, AHome: string): Integer;
begin
  Result := 0;
  if (ASession = nil) or (ABuf = nil) then
  begin
    SetLength(FOverlay, 0);
    Exit;
  end;
  Result := ASession.ScanLinks(ABuf, ATheme, ARoot, AHome, FOverlay);
end;

procedure TLoopLinkOverlay.ApplyToTerminal(ATerm: TTerminal);
begin
  if ATerm = nil then
    Exit;
  ATerm.SetLinkOverlay(FOverlay);
end;

procedure TLoopLinkOverlay.Clear;
begin
  SetLength(FOverlay, 0);
end;

function TLoopLinkOverlay.Count: Integer;
begin
  Result := System.Length(FOverlay);
end;

{ ── TLoopFoldSync ── }

procedure TLoopFoldSync.Restore(ASession: TuiSession; AFold: IFoldPort;
  const AHome, ARoot: string; const ASnap: TSessionSnapshot);
var
  LIds: TuiFoldIdArray;
  LNav: INavPort;
begin
  if (ASession = nil) or (AFold = nil) then
    Exit;
  if ASnap.Id = FBoundId then
    Exit;
  FBoundId := ASnap.Id;
  ASession.SetSessionHome(AHome);
  ASession.SetWorkRoot(ARoot);
  LIds := AFold.TakeFoldIds;
  ASession.RestoreFoldIds(LIds);
  FSyncedJson := TuiFoldIdsToJson(ASession.FoldTreeIds);
  { T4.6：换绑时回灌编辑器导航态（同一桥由 IFoldPort QI 得 INavPort；
    缺席即 fail-soft 不回灌）。FNavSyncedJson 取回灌后的规范 JSON，
    坏/旧盘形会在首拍被规范写覆盖（与折叠同形）。 }
  LNav := nil;
  if AFold.QueryInterface(INavPort, LNav) = 0 then
    ASession.RestoreEditorNav(LNav.LoadNavStateJson);
  FNavSyncedJson := ASession.EditorNavJson;
end;

procedure TLoopFoldSync.Sync(ASession: TuiSession; AFold: IFoldPort);
var
  LIds: TuiFoldIdArray;
  LJson, LNavJson: string;
  LNav: INavPort;
begin
  if (ASession = nil) or (AFold = nil) then
    Exit;
  { D-T1 bound 守卫：换绑后旧会话 Sync 拒写，顺序由代码保证不由调用方保证。
    FBoundId 只在 Restore 更新；此处比对会话当前 Status.SessionId，不一致即旧会话残留调用。 }
  if (FBoundId <> '') and (ASession.State.Status.SessionId <> '') and
    (ASession.State.Status.SessionId <> FBoundId) then
    Exit;
  { 权威覆盖对账：指纹取归一后盘形（与 SaveUiFoldState 落盘字节一致），
    避免预归一 LJson 与盘上归一形分叉。 }
  LIds := TuiFoldSetNormalize(ASession.FoldTreeIds);
  LJson := TuiFoldIdsToJson(LIds);
  if LJson <> FSyncedJson then
    { 补刀 M1：落盘失败不推进指纹，下拍重试（Save 静默报 False，见 cells）。 }
    if AFold.SaveUiFoldState(LIds) then
      FSyncedJson := LJson;
  { T4.6 导航态：同桥 QI INavPort（缺席 fail-soft 跳过）；JSON 指纹 diff
    命中即零写，变化才原子落盘，失败不推进指纹（下拍重试）。 }
  LNav := nil;
  if AFold.QueryInterface(INavPort, LNav) = 0 then
  begin
    LNavJson := ASession.EditorNavJson;
    if LNavJson <> FNavSyncedJson then
      if LNav.SaveNavStateJson(LNavJson) then
        FNavSyncedJson := LNavJson;
  end;
end;

{ S45b turn边界对账：只在turn结束拍调用；常态指纹命中零写 }
procedure TLoopFoldSync.SyncTree(ASession: TuiSession; ATree: ITreeFoldPort);
var
  LJson, LEmptyJson: string;
  LEmpty: TuiFoldIdArray;
begin
  if (ASession = nil) or (ATree = nil) then
    Exit;
  { 补刀：与 Sync 同形 bound 守卫，旧会话残留调用拒写工作区桶。 }
  if (FBoundId <> '') and (ASession.State.Status.SessionId <> '') and
    (ASession.State.Status.SessionId <> FBoundId) then
    Exit;
  { 空基线即空集指纹，首拍空对空零写 }
  if FTreeSyncedJson = '' then
  begin
    LEmpty := nil;
    LEmptyJson := TuiFoldIdsToJson(LEmpty);
    FTreeSyncedJson := LEmptyJson;
  end;
  LJson := TuiFoldIdsToJson(TuiFoldSetNormalize(ASession.State.Tree.Collapsed));
  if LJson = FTreeSyncedJson then
    Exit;
  { 补刀 M1：失败不推进指纹，下拍重试。 }
  if ATree.SaveTreeFoldJson(LJson) then
    FTreeSyncedJson := LJson;
end;

{ ── TLoopStatePump ── }

{ P3-panel row5：断点面板泵缝（只读；ASnapPort=nil 即空行文；
  False 即空表不断旧行；cap 经快照窄口 BreakpointCapped（本地桥恒
  False=不灰；daemon 面 IdeCaps 另见 server CONTRACT §9.5）。
  P2-26：跟随在场时行文先读 daemon（LoopBpFollowNote 好形即覆盖，
  余下走本地；面板是状态面，硬错/坏形不断本地行——命令面错行语义
  只属 slash 回显分支）。 }
function LoopBpListNote(ASnapPort: ISnapshotPort): string; forward;
function LoopBpCapped(ASnapPort: ISnapshotPort): Boolean; forward;
{ P2-6 jobs 宿主节拍泵缝（只读泵形：ASnapPort=nil 即 0；
  收割>0 即需重渲（镜像已由桥侧同步刷新，下拍 PollSnapshot 即见）；
  空表/无会话即 0，fail-closed 不抛）。 }
function LoopJobsTick(ASnapPort: ISnapshotPort): Integer; forward;

constructor TLoopStatePump.Create;
begin
  inherited Create;
  FWasRunning := False;
  FTurnStartedAt := 0;
  FTurnEnded := False;
  FJobsDone := False;
  FLastText := '';
  FLastThink := '';
  FLastPhase := spNone;
end;

function TLoopStatePump.ConsumeTurnEnded: Boolean;
begin
  Result := FTurnEnded;
  FTurnEnded := False;
end;

{ P2-11 jobs 完成下降沿实现（见上注）。 }
function TLoopStatePump.ConsumeJobsDone: Boolean;
begin
  Result := FJobsDone;
  FJobsDone := False;
end;

{ P2-6 jobs 宿主节拍泵缝实现（见上注）。 }
function LoopJobsTick(ASnapPort: ISnapshotPort): Integer;
begin
  Result := 0;
  if ASnapPort = nil then
    Exit;
  Result := ASnapPort.JobsTick;
  if Result < 0 then
    Result := 0;
end;

{ P3-panel row5 缝实现（见上注）。 }
function LoopBpListNote(ASnapPort: ISnapshotPort): string;
var
  LNote: string;
begin
  Result := BreakpointEmptyNoteText;
  if ASnapPort = nil then
    Exit;
  if ASnapPort.BreakpointList(LNote) then
    Result := LNote;
end;

{ P2-26 面板跟随取数（见上注；daemon 好形即 True + 行文，余下 False
  走本地窄口；硬错/坏形不断本地行——面板是状态面非命令面）。 }
function LoopBpFollowNote(const ASockPath, AToken, ASessionId: string;
  out ANote: string): Boolean;
var
  LJson, LErr: string;
begin
  ANote := '';
  Result := False;
  if Trim(ASockPath) = '' then
    Exit;
  if TuiUdsFetchBreakpoints(ASockPath, AToken, ASessionId, LJson, LErr) <>
    urDaemon then
    Exit;
  if not TuiBreakpointListNoteOf(LJson, ANote) then
    Exit;
  Result := True;
end;

{ P2-36 跟随 queue 快照应用实现（见上注；只读投影比对，写点只经
  session 公开 setters，不碰内部域；stale 只写态不求重渲；
  P2-37 对端位翻转求重渲）。 }
function LoopFollowQueueApply(ASession: TuiSession;
  const ASnapJson: string): Boolean;
var
  LPos: Integer;
  LWait: Int64;
  LCan, LCancelled, LStale: Boolean;
  LBy: string;
  LOldPos: Integer;
  LOldWait: Int64;
  LOldStale, LOldCancel, LOldPeer: Boolean;
  LOldErr: string;
  LNewPos: Integer;
  LNewWait: Int64;
  LNewStale, LNewCancel, LNewPeer: Boolean;
  LNewErr: string;
begin
  Result := False;
  if ASession = nil then
    Exit;
  if Trim(ASnapJson) = '' then
    Exit;
  if not TuiUdsParseFollowQueue(ASnapJson, LPos, LWait, LCan, LCancelled,
    LStale, LBy) then
    Exit;
  ASession.FollowStateProj(LOldPos, LOldWait, LOldStale, LOldCancel,
    LOldPeer, LOldErr);
  ASession.SetFollowQueue(LPos, LWait);
  ASession.SetFollowStale(LStale);
  if LCancelled then
    ASession.NotePeerCancel
  else
    ASession.ClearPeerCancelNote;
  ASession.FollowStateProj(LNewPos, LNewWait, LNewStale, LNewCancel,
    LNewPeer, LNewErr);
  Result := (LNewPos <> LOldPos) or (LNewWait <> LOldWait) or
    (LNewPeer <> LOldPeer);
end;

{ P2-36 跟随清零实现（见上注；只经公开 setters 投影比对；
  纯 stale 清零只写态不求重渲）。 }
function LoopFollowClear(ASession: TuiSession): Boolean;
var
  LOldPos: Integer;
  LOldWait: Int64;
  LOldStale, LOldCancel, LOldPeer: Boolean;
  LOldErr: string;
  LNewPos: Integer;
  LNewWait: Int64;
  LNewStale, LNewCancel, LNewPeer: Boolean;
  LNewErr: string;
begin
  Result := False;
  if ASession = nil then
    Exit;
  ASession.FollowStateProj(LOldPos, LOldWait, LOldStale, LOldCancel,
    LOldPeer, LOldErr);
  ASession.ClearFollow;
  ASession.FollowStateProj(LNewPos, LNewWait, LNewStale, LNewCancel,
    LNewPeer, LNewErr);
  Result := (LNewPos <> LOldPos) or (LNewWait <> LOldWait);
end;

{ P2-30 TCP 臂面板跟随取数实现（见上注）。 }
function LoopBpFollowTcpNote(const AAddr: string; APort: UInt16;
  AHasTcp: Boolean; const AToken, ASessionId: string;
  out ANote: string): Boolean;
var
  LJson, LErr: string;
begin
  ANote := '';
  Result := False;
  if not AHasTcp then
    Exit;
  if TuiTcpFetchBreakpoints(AAddr, APort, AHasTcp, AToken, ASessionId,
    LJson, LErr) <> urDaemon then
    Exit;
  if not TuiBreakpointListNoteOf(LJson, ANote) then
    Exit;
  Result := True;
end;

function LoopBpCapped(ASnapPort: ISnapshotPort): Boolean;
var
  LCapped: Boolean;
begin
  { 窄口 fail-closed：nil/False 即不灰（恒显面板）；True 即 cap=False 灰显。 }
  Result := False;
  if ASnapPort = nil then
    Exit;
  if ASnapPort.BreakpointCapped(LCapped) then
    Result := LCapped;
end;

function TLoopStatePump.PumpStream(ASession: TuiSession;
  ASnapPort: ISnapshotPort): Boolean;
var
  LStream, LThink: string;
  LPhase: TStreamPhase;
begin
  Result := False;
  if ASession = nil then
    Exit;
  if ASnapPort <> nil then
    LPhase := ASnapPort.PollStreamTail(LThink, LStream)
  else
  begin
    LStream := '';
    LThink := '';
    LPhase := spNone;
  end;
  FLastPhase := LPhase;
  if (LStream <> FLastText) or (LThink <> FLastThink) then
  begin
    ASession.UpdateStreamingTail(LThink, LStream);
    FLastText := LStream;
    FLastThink := LThink;
    Result := True;
  end;
end;

function TLoopStatePump.PumpSnapshot(ASession: TuiSession;
  ASnapPort: ISnapshotPort; AWorkspace: IWorkspacePort; ANowSec: Double;
  AFold: TLoopFoldSync; AFoldPort: IFoldPort;
  const AHome, ARoot: string;
  const AUdsSock: string = ''; const AUdsToken: string = '';
  const AFollowAddr: string = ''; AFollowPort: UInt16 = 0;
  AFollowTcp: Boolean = False): Boolean;
var
  Snap: TSessionSnapshot;
  St: TTuiStatusInfo;
  WI: TTuiWorkspaceInfo;
  LRun: Boolean;
  LJobs: Integer;
  LBpNote: string;
  LBpFollowed: Boolean;
  LBpRows: code888.tui.app.TBreakpointPanelRowArray;
begin
  Result := False;
  if (ASession = nil) or (ASnapPort = nil) then
    Exit;
  if not ASnapPort.PollSnapshot(Snap) then
    Exit;
  ASession.SetSnapshot(Snap);
  Result := True;
  if AFold <> nil then
    AFold.Restore(ASession, AFoldPort, AHome, ARoot, Snap);
  St := Default(TTuiStatusInfo);
  St.State := TuiEffectiveStateText(Snap.State,
    ASession.StreamTailActive and (FLastPhase = spThinking));
  St.SessionId := Snap.Id;
  St.Root := Snap.Root;
  St.TokensUsed := Snap.Budget.TokensUsed;
  St.TokensLimit := Snap.Budget.TokensLimit;
  if Snap.Budget.TokensLimit > 0 then
    St.BudgetPct := Trunc(
      (Snap.Budget.TokensUsed * 100) / Snap.Budget.TokensLimit)
  else
    St.BudgetPct := 0;
  if AWorkspace <> nil then
    WI := AWorkspace.WorkspaceInfo
  else
    WI := Default(TTuiWorkspaceInfo);
  St.Workspace := WI.State;
  St.WorkspaceActive := WI.Active;
  St.WorkspaceNote := WI.Note;
  LRun := TuiTurnActive(St.State);
  if TuiLatchTurnStart(LRun, FWasRunning, ANowSec, FTurnStartedAt) and
     not LRun then
    FTurnEnded := True;
  St.TurnStartedAt := FTurnStartedAt;
  St.ModelName := Snap.ModelName;
  St.Effort := Snap.Effort;
  { R-B61：失败原因上状态栏（渲染侧只在 State=Failed 时才显示，此处原样带出）。 }
  St.ErrorText := Snap.ErrorText;
  ASession.UpdateStatus(St);
  ASession.UpdateSide(code888.tui.session.derive.TuiSideFromSnapshot(Snap));
  { P2-26：跟随在场即面板行先读 daemon（好形即覆盖本地行；余下走本地）。
    P2-30 TCP 臂（AFollowTcp 即 LoopBpFollowTcpNote 同语义；正交）。 }
  if AFollowTcp then
    LBpFollowed := LoopBpFollowTcpNote(AFollowAddr, AFollowPort, AFollowTcp,
      AUdsToken, Snap.Id, LBpNote)
  else
    LBpFollowed := LoopBpFollowNote(AUdsSock, AUdsToken, Snap.Id, LBpNote);
  if LBpFollowed then
    LBpNote := LBpNote
  else
    LBpNote := LoopBpListNote(ASnapPort);
  { P2-27：cap = 窄口 OR 行数推导（满表精确判据；跟随/本地双分支同口径）。 }
  LBpRows := code888.tui.session.derive.TuiBreakpointPanelRowsFromNote(
    LBpNote, CODE888_TUI_BREAKPOINT_CAND_CAP);
  ASession.UpdateBreakpoints(LBpRows,
    LoopBpCapped(ASnapPort) or
    code888.tui.session.derive.TuiBreakpointCappedOf(
      Length(LBpRows), CODE888_TUI_BREAKPOINT_CAND_CAP));
  ASession.UpdateTodo(code888.tui.session.derive.TuiTodoFromSnapshot(Snap));
  ASession.UpdatePlan(code888.tui.session.derive.TuiPlanFromSnapshot(Snap));
  { P2-6 jobs 宿主节拍泵（与快照同 tick 同分支，见 PumpHead 同位注记；
    先取值再判，短路写法会吞空表那一次驱动）+ P2-11 完成下降沿
    （收割>0 即置 FJobsDone，loop 消费后回显完成行）。 }
  LJobs := LoopJobsTick(ASnapPort);
  if LJobs > 0 then
  begin
    Result := True;
    FJobsDone := True;
  end;
  ASession.RequestStatusRefresh;
end;

{ D-UDS-L1 跟随轮询泵（见接口注）：短连接组经 udssnap 单源，server 接触
  不出 udssnap（D2-TUI-SERVER-USES 守卫）；nil 会话/空路径 fail-closed
  （空路径即 --local，静默清错行 + 清排队/stale 无操作）。
  P2-36：daemon 臂经 `LoopFollowQueueApply` 投影快照 queue/stale
  （无快照即 `LoopFollowClear` 清零）；本地臂经 `LoopFollowClear`
  （无远端即无排队）；硬错不动排队（无有效快照 fail-closed）。
  P2-161 W4：AStreamOwns 即跟随/错行归事件流，本泵退化为快照刷新腿
  （见接口注）。 }
function TLoopStatePump.PumpUdsFollow(ASession: TuiSession;
  const ASockPath, AToken, ASessionId: string;
  AStreamOwns: Boolean): Boolean;
var
  LList, LSnap, LErr: string;
  R: TUdsSnapRoute;
begin
  Result := False;
  if ASession = nil then
    Exit;
  if Trim(ASockPath) = '' then
  begin
    if AStreamOwns then
      Exit;
    if ASession.UdsError <> '' then
    begin
      ASession.ClearUdsError;
      Result := True;
    end;
    if LoopFollowClear(ASession) then
      Result := True;
    Exit;
  end;
  R := TuiUdsPollFollow(ASockPath, AToken, ASessionId, LList, LSnap, LErr);
  case R of
    urDaemon:
      begin
        if (not AStreamOwns) and (ASession.UdsError <> '') then
        begin
          ASession.ClearUdsError;
          Result := True;
        end;
        if Trim(LSnap) = '' then
        begin
          if (not AStreamOwns) and LoopFollowClear(ASession) then
            Result := True;
        end
        else if LoopFollowQueueApply(ASession, LSnap) then
          Result := True;
      end;
    urHardError:
      if not AStreamOwns then
      begin
        ASession.SetUdsError(LErr);
        Result := True;
      end;
    urLocal:
      if not AStreamOwns then
      begin
        if ASession.UdsError <> '' then
        begin
          ASession.ClearUdsError;
          Result := True;
        end;
        if LoopFollowClear(ASession) then
          Result := True;
      end;
  end;
end;

{ P2-30 TCP 臂跟随轮询泵实现（见接口注；与 PumpUdsFollow 同口径；
  AHasTcp=False 即本地零噪音；拒连即硬错禁回退；
  P2-36 queue 投影与 UDS 同形）。 }
function TLoopStatePump.PumpTcpFollow(ASession: TuiSession; const AAddr: string;
  APort: UInt16; AHasTcp: Boolean; const AToken,
  ASessionId: string): Boolean;
var
  LList, LSnap, LErr: string;
  R: TUdsSnapRoute;
begin
  Result := False;
  if ASession = nil then
    Exit;
  if not AHasTcp then
  begin
    if ASession.UdsError <> '' then
    begin
      ASession.ClearUdsError;
      Result := True;
    end;
    if LoopFollowClear(ASession) then
      Result := True;
    Exit;
  end;
  R := TuiTcpPollFollow(AAddr, APort, AHasTcp, AToken, ASessionId,
    LList, LSnap, LErr);
  case R of
    urDaemon:
      begin
        if ASession.UdsError <> '' then
        begin
          ASession.ClearUdsError;
          Result := True;
        end;
        if Trim(LSnap) = '' then
        begin
          if LoopFollowClear(ASession) then
            Result := True;
        end
        else if LoopFollowQueueApply(ASession, LSnap) then
          Result := True;
      end;
    urHardError:
      begin
        ASession.SetUdsError(LErr);
        Result := True;
      end;
    urLocal:
      begin
        if ASession.UdsError <> '' then
        begin
          ASession.ClearUdsError;
          Result := True;
        end;
        if LoopFollowClear(ASession) then
          Result := True;
      end;
  end;
end;

function TLoopStatePump.PumpAux(ASession: TuiSession;
  ASnapPort: ISnapshotPort; ANowSec: Double): Boolean;
var
  LOpt: string;
  LOk: Boolean;
  LTool, LReason: string;
  LConfirmInput: string;
  LWas: Boolean;
begin
  Result := False;
  if ASession = nil then
    Exit;
  if ASession.AdvanceScrollStream(ANowSec) then
    Result := True;
  if ASession.AdvanceCopyHint(ANowSec) then
    Result := True;
  if ASession.PumpStatusCommand(ANowSec) then
    Result := True;
  if ASession.UpdateRetryCountdown(ANowSec) then
    Result := True;
  if ASnapPort = nil then
    Exit;
  if ASnapPort.PollOptimizeResult(LOpt, LOk) then
  begin
    ASession.SetOptimizeResult(LOpt, LOk);
    Result := True;
  end;
  if ASnapPort.PollConfirm(LTool, LReason, LConfirmInput) then
  begin
    LWas := ASession.ConfirmOpen;
    { R-B33：只在确认新打开时装配；每帧重装会把 stage/selected/feedback
      重置回权限阶段（真 tmux 里 a/→ 刚切换就被下一帧吃掉）。 }
    if not LWas then
    begin
      ASession.SetConfirmPending(LTool, LReason, LConfirmInput);
      Result := True;
    end;
  end;
end;

function TLoopStatePump.PumpHead(ASession: TuiSession;
  ASnapPort: ISnapshotPort; AWorkspace: IWorkspacePort; ANowSec: Double;
  AFold: TLoopFoldSync; AFoldPort: IFoldPort;
  const AHome, ARoot: string;
  const AUdsSock: string = ''; const AUdsToken: string = '';
  const AFollowAddr: string = ''; AFollowPort: UInt16 = 0;
  AFollowTcp: Boolean = False): Boolean;
var
  LStream, LThink: string;
  LPhase: TStreamPhase;
  Snap: TSessionSnapshot;
  St: TTuiStatusInfo;
  WI: TTuiWorkspaceInfo;
  LRun: Boolean;
  LJobs: Integer;
  LBpNote: string;
  LBpFollowed: Boolean;
  LBpRows: code888.tui.app.TBreakpointPanelRowArray;
begin
  Result := False;
  if ASession = nil then
    Exit;
  ASession.NowSeconds := ANowSec;
  if ASnapPort <> nil then
    LPhase := ASnapPort.PollStreamTail(LThink, LStream)
  else
  begin
    LStream := '';
    LThink := '';
    LPhase := spNone;
  end;
  FLastPhase := LPhase;
  if ASession.AdvanceScrollStream(ANowSec) then
    Result := True;
  if ASession.AdvanceCopyHint(ANowSec) then
    Result := True;
  if (LStream <> FLastText) or (LThink <> FLastThink) then
  begin
    ASession.UpdateStreamingTail(LThink, LStream);
    FLastText := LStream;
    FLastThink := LThink;
    Result := True;
  end;
  if (ASnapPort = nil) or (not ASnapPort.PollSnapshot(Snap)) then
    Exit;
  ASession.SetSnapshot(Snap);
  Result := True;
  if AFold <> nil then
    AFold.Restore(ASession, AFoldPort, AHome, ARoot, Snap);
  St := Default(TTuiStatusInfo);
  St.State := TuiEffectiveStateText(Snap.State,
    ASession.StreamTailActive and (LPhase = spThinking));
  St.SessionId := Snap.Id;
  St.Root := Snap.Root;
  St.TokensUsed := Snap.Budget.TokensUsed;
  St.TokensLimit := Snap.Budget.TokensLimit;
  if Snap.Budget.TokensLimit > 0 then
    St.BudgetPct := Trunc(
      (Snap.Budget.TokensUsed * 100) / Snap.Budget.TokensLimit)
  else
    St.BudgetPct := 0;
  if AWorkspace <> nil then
    WI := AWorkspace.WorkspaceInfo
  else
    WI := Default(TTuiWorkspaceInfo);
  St.Workspace := WI.State;
  St.WorkspaceActive := WI.Active;
  St.WorkspaceNote := WI.Note;
  LRun := TuiTurnActive(St.State);
  if TuiLatchTurnStart(LRun, FWasRunning, ANowSec, FTurnStartedAt) and
     not LRun then
    FTurnEnded := True;
  St.TurnStartedAt := FTurnStartedAt;
  St.ModelName := Snap.ModelName;
  St.Effort := Snap.Effort;
  { R-B61：失败原因上状态栏（渲染侧只在 State=Failed 时才显示，此处原样带出）。 }
  St.ErrorText := Snap.ErrorText;
  ASession.UpdateStatus(St);
  ASession.UpdateSide(code888.tui.session.derive.TuiSideFromSnapshot(Snap));
  { P2-26：跟随在场即面板行先读 daemon（与 PumpSnapshot 同位同语义）。
    P2-30 TCP 臂（AFollowTcp 即 LoopBpFollowTcpNote 同语义；正交）。 }
  if AFollowTcp then
    LBpFollowed := LoopBpFollowTcpNote(AFollowAddr, AFollowPort, AFollowTcp,
      AUdsToken, Snap.Id, LBpNote)
  else
    LBpFollowed := LoopBpFollowNote(AUdsSock, AUdsToken, Snap.Id, LBpNote);
  if LBpFollowed then
    LBpNote := LBpNote
  else
    LBpNote := LoopBpListNote(ASnapPort);
  { P2-27：cap = 窄口 OR 行数推导（满表精确判据；跟随/本地双分支同口径）。 }
  LBpRows := code888.tui.session.derive.TuiBreakpointPanelRowsFromNote(
    LBpNote, CODE888_TUI_BREAKPOINT_CAND_CAP);
  ASession.UpdateBreakpoints(LBpRows,
    LoopBpCapped(ASnapPort) or
    code888.tui.session.derive.TuiBreakpointCappedOf(
      Length(LBpRows), CODE888_TUI_BREAKPOINT_CAND_CAP));
  ASession.UpdateTodo(code888.tui.session.derive.TuiTodoFromSnapshot(Snap));
  ASession.UpdatePlan(code888.tui.session.derive.TuiPlanFromSnapshot(Snap));
  { P2-6 jobs 宿主节拍泵（与快照同 tick 同分支：无前台 turn 时推进
    心跳 + 终态落轨；每拍恒驱一次（空表即 0 零行为差）；收割>0 即
    需重渲。先取值再判——短路写法会吞空表那一次驱动）+ P2-11 完成
    下降沿（收割>0 即置 FJobsDone，loop 消费后回显完成行）。 }
  LJobs := LoopJobsTick(ASnapPort);
  if LJobs > 0 then
  begin
    Result := True;
    FJobsDone := True;
  end;
  ASession.RequestStatusRefresh;
end;

function TLoopStatePump.PumpTail(ASession: TuiSession;
  ASnapPort: ISnapshotPort; AFoldPort: IFoldPort; ANowSec: Double;
  AFold: TLoopFoldSync): Boolean;
var
  LOpt: string;
  LOk: Boolean;
  LTool, LReason: string;
  LConfirmInput: string;
  LWas: Boolean;
begin
  Result := False;
  if ASession = nil then
    Exit;
  if ASession.PumpStatusCommand(ANowSec) then
    Result := True;
  if ASession.UpdateRetryCountdown(ANowSec) then
    Result := True;
  if ASnapPort <> nil then
  begin
    if ASnapPort.PollOptimizeResult(LOpt, LOk) then
    begin
      ASession.SetOptimizeResult(LOpt, LOk);
      Result := True;
    end;
    if ASnapPort.PollConfirm(LTool, LReason, LConfirmInput) then
    begin
      LWas := ASession.ConfirmOpen;
      { R-B33：同 PumpAux——只在确认新打开时装配。 }
      if not LWas then
      begin
        ASession.SetConfirmPending(LTool, LReason, LConfirmInput);
        Result := True;
      end;
    end;
  end;
  if (AFold <> nil) and (AFoldPort <> nil) then
    AFold.Sync(ASession, AFoldPort);
end;

end.
