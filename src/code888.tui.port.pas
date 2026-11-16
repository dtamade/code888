unit code888.tui.port;

{**
 * M13 S8 — TUI ↔ runtime 边界端口（依赖反转）。
 *
 * TUI 核心（session/loop）经本接口与 runtime 交互，不直连 runtime/
 * workspace 写路径：门测注入 Fake 实现；真接线只在装配点（cli main）。
 * 快照面为 session 门面只读镜像的零拷贝别名（单源，经 session 门面透传 core/
 * 不直连 migration/project）；符合 CONTRACT §6 不变量 2/3（TUI 不得直接访问
 * workspace/git/provider；Agent 写路径只经 runtime）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.buffer,
  nextpas.core.fs.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.runtime.breakpoint,
  code888.runtime.jobs,
  code888.session,
  code888.tui.foldpersist;

type
  { 快照面：session 门面只读镜像的零拷贝别名（单源；经 session 门面透传 core） }
  TSessionSnapshot = code888.session.TSessionSnapshot;
  TSessionMetaArray = code888.session.TSessionMetaArray;
  TuiFoldIdArray = code888.tui.foldpersist.TuiFoldIdArray;

  { 运行时桥快照轮询与流式通道抽象（原 TRuntimeBridge 具体方法提升至端口） }
  TStreamPhase = (spNone, spThinking, spText);
  { E3-T7-α 外部变更观察主类型（core TFsWatchKind 的应用侧镜像：端口不
    暴露 core 事件记录，tick 消费面只认主类型；序与 core 同向便于映射）。 }
  TTuiWatchKind = (twkNone, twkCreated, twkDeleted, twkModified, twkOverflow,
    twkOther);
  TTuiWorkspaceInfo = record
    State: string;
    Active: string;
    Note: string;
  end;

  { 动作单源：input 纯键位映射与 app Dispatch 同向依赖本端口，
    打破 input→app 高层引用（零运行时成本，枚举序保持稳定） }
  TTuiAction = (
    taNone,
    taAppendUser,
    taAppendAgent,
    taAppendTool,
    taScrollTop,
    taScrollBottom,
    taScrollBy,
    taScrollToRow,
    taWrapWidth,
    taLayout,
    taTypeChar,
    taBackspace,
    taComposerMove,
    taEnter,
    taCancel,
    taEscape,
    taTogglePanels,
    taToggleFold,
    taSlashNext,
    taSlashPrev,
    taSlashTab,
    taSlashCommand,
    taSubviewNext,
    taToggleTreeFold,
    taModalOpen,
    taModalClose,
    taModalSelNext,
    taModalSelPrev,
    taModalAction,
    taRecentSelNext,
    taRecentSelPrev,
    taRecentClose,
    taRecentAction,
    taTreeSelNext,
    taTreeSelPrev,
    taTreeHome,
    taTreeEnd,
    taTreeToggleProject,
    taTreeSelAt,
    taTreeFilterSet,
    { FM-A：右栏页签切换（末位追加，既有序号不动；Context 保底面经
      页签态直达，不经窄口）。 }
    taFilePaneNext,
    taFilePanePrev,
    { T4.5：命令面板/帮助 overlay（末位追加，既有序号不动；内存序、
      非持久化 ABI）。reducer 只翻 TTuiState.Command 标志，导航键路在
      keyroute 的 KeyCommandPalette/KeyHelpOverlay。 }
    taCommandPalette,
    taHelpOverlay
  );

  { t01 只读仓储面：复核 diff 经本面查询，不直连 workspace.git；
    加法，IRuntimePort 不动；桥经 core git/fs 只读实现，失败收敛不抛。 }
  TWorkspaceDiffHunk = record
    FileOld: string;
    FileNew: string;
    OldStart: Integer;
    OldCount: Integer;
    NewStart: Integer;
    NewCount: Integer;
    Header: string;
    Lines: array of string;
  end;
  TWorkspaceDiffHunkArray = array of TWorkspaceDiffHunk;

  { P2-14 jobs 在表行（单源行文的最小行单位；解析/快照两路只备行数组，
    文本环唯一）：Id/State 为行文原串（State 取 `JobStateToStr` 值），
    Beat 为心跳数。 }
  TUiJobRow = record
    Id: string;
    State: string;
    Beat: Int64;
  end;
  TUiJobRowArray = array of TUiJobRow;

  { E2-T1 读面回包状态（桥只报事实，verdict 裁决在 feature 域
    EditorOpenVerdictOf；tfrTooLarge 由桥前置判 size，不读入内存）。 }
  TuiFileReadStatus = (tfrOk, tfrTooLarge, tfrNotFound, tfrIoError);

  IWorkspaceRead = interface
    ['{3F1A2B4C-5D6E-4F70-A8B9-C0D1E2F30405}']
    { 向上查找 .git，命中返仓根，否则 ''；空参/异常收敛 ''，不抛。 }
    function RepoDiscover(const AStartPath: string): string;
    { 只读差异：AWorkRoot 为发现起点，ARef 常为 'HEAD'；
      True=成功（空数组=无变更），False=失败（AHunks=nil，AError 诊断）；不抛。 }
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
  end;

  { t09 运行窄口：turn 生命周期 + 退出；不抛（桥侧语义不变）。 }
  IRunPort = interface
    ['{7A1B2C3D-4E5F-4601-8A2B-0D1E2F304091}']
    { 提交用户输入（Enter）→ 发起一轮 agent 运行 }
    procedure RunRequest(const AText: string);
    { 取消当前运行（UI 取消，不删会话目录，CONTRACT §7） }
    procedure CancelRun;
    { /resume <id>：恢复既有会话 }
    procedure ResumeSession(const AId: string);
    { /new：新建会话 }
    procedure NewSession;
    { /continue：重发最后用户消息 }
    procedure ContinueRun;
    { S33b：/optimize——提示词优化（provider completion 一回合，异步）
      结果经 ISnapshotPort.PollOptimizeResult 回注 }
    procedure OptimizePrompt(const AText: string);
    { 刷新状态条（budget/session/state） }
    procedure RequestStatus;
    { T-23：/model 选择面——清单（当前模型 + 族缺省，稳定序）与切换
      （校验 + 记 meta + 下发；失败 ANote 为原因/可用清单，不抛）。
      AModel='' + AResetModel=False = 只改 effort；AResetModel=True =
      清除选择回落下一级来源（配置/provider 基线）；AEffortGiven=False
      表示保留当前强度。 }
    function ModelChoices(out AChoices: TStringArray; out ANote: string): Boolean;
    function SelectModel(const AModel, AEffort: string; AResetModel,
      AEffortGiven: Boolean; out ANote: string): Boolean;
    { P3-bptui：断点设点（管理表 + 推送本地 runtime；忙态/无会话/坏参
      即 False + ANote 回执，不抛）。
      P2-47：显式 enabled 入口（与 CLI `--disabled`/daemon 同语义）；
      P2-61：恒启用旧别名删除（零生产/门测调用，见 P2-56；旧形语义由
      BreakpointSetEnabled(...,True) 单源承载）。 }
    function BreakpointSetEnabled(const ATool, AInput: string;
      AEnabled: Boolean; out ANote: string): Boolean;
    { P3-bptui：断点清除（幂等：未知 Id 亦 True，ANote 区分在席/缺席）。 }
    function BreakpointClear(const AId: string;
      out ANote: string): Boolean;
    { /quit：退出 TUI }
    procedure Quit;
    function GetQuitRequested: Boolean;
    property QuitRequested: Boolean read GetQuitRequested;
    { E2-T1 写面（CONTRACT §31：写只经窄口，TUI 不自执行）：原子写
      （core fs.WriteAtomic = 同目录临时 + rename），权限沿原文件
      Stat.Permission（缺省 PermDefault）；失败即 False + ANote（调用方
      保 buffer 与 dirty 态，不静默丢字）；不抛。 }
    function FileSave(const APath, AText: string; out ANote: string): Boolean;
    { E2-T1 外部编辑器回退（机械面）：$VISUAL > $EDITOR > vi，
      SplitCommandLine 解析，临时副本 0600（内容 = ASeedText，原文件不动），
      stdio 继承（终端挂起/恢复归调用方），结束删临时件；机械探测回包 =
      退出码 / 原文件 stale（size+mtime 变）/ 新文超帽 / 新文含 NUL 或非
      UTF-8；**裁决不在此**——TUI 侧 ExternalEditDecide 判
      eeoApplied/eeoKeptOriginal。无法执行（无编辑器/种子失败）即 False +
      ANote。不抛。 }
    function ExternalEditRun(const APath, ASeedText: string; ACap: Int64;
      out ANewText: string; out AExitCode: Integer;
      out AStale, ANewOverCap, ANewBad: Boolean;
      out ANote: string): Boolean;
    { R-B37：本会话 always 授权驾驶舱（只读列举 / 按键撤销 / 全清）。
      list：ANote = 行文（空表给明确空态）；True=成功。
      clear：AIndex 1..N 键或 0=全清；ANote 回执含删掉几条；未知索引
      False（不静默）。忙态与 turn 竞争同一审批表 → 统一走桥锁，不抛。 }
    function PermissionsList(out ANote: string): Boolean;
    function PermissionsClear(AIndex: Integer; out ANote: string): Boolean;
    { R-B42/R-B45：远端结果镜像进本地表——跟随态远端权威，但断链切回
      本地态时本地表不能留旧授权（否则“撤销过”的键复活）。镜像 = 用远端
      键集整体替换本地 always 键（精确键保留）。
      返回 False = 满表全回滚（本地表未改动；UI 须报告镜像失败）。 }
    function MirrorPermissions(const AKeys: array of string): Boolean;
    { R-B42：远端全清后的本地镜像（清空 always 键，保留精确键）。 }
    { R-B57：返回 False = 本地镜像失败（精确键超限），远端已清但本地仍留着
      旧 always 授权 —— 回执必须说明，否则用户以为撤销生效。 }
    function ClearPermissions: Boolean;
    { R-B51：项目层放宽规则的接受。AIndex=0 只列出待接受（ANote 为清单）；
      AIndex=-1 全部接受；AIndex>=1 接受第 n 条。成功后重装权限上下文，
      让规则立刻生效（不需重启）。 }
    function PermissionsAccept(AIndex: Integer; out ANote: string): Boolean;
    { R-B52：撤销项目层已接受规则。AIndex=0 列出已接受；-1 全部撤销；
      n 撤销第 n 条。撤销后规则立即失效（重装权限上下文）。 }
    function PermissionsRevoke(AIndex: Integer; out ANote: string): Boolean;
  end;

  { t09 快照窄口：轮询只读镜像/流尾/优化/问询 + 最近会话；零拷贝别名，不抛。 }
  ISnapshotPort = interface
    ['{7A1B2C3D-4E5F-4602-8A2B-0D1E2F304092}']
    { 快照面轮询（原 TRuntimeBridge 能力经端口暴露） }
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    { B3a：confirm 问询轮询（worker 阻塞中 → 主循环开模态应答）。
      True = 有待决问询（ATool/AReason 为展示文本） }
    function PollConfirm(out ATool, AReason: string): Boolean; overload;
    { R-B33：带出待决工具 input。 }
    function PollConfirm(out ATool, AReason, AInputJson: string): Boolean;
      overload;
    { B3a：confirm 应答（主循环模态键 → worker 唤醒；无待决 = no-op）。
      B69：拒绝可附理由经 AFeedback 回传（''=无理由） }
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    { F-F：always 批准应答（主循环模态键 → worker 唤醒 + Always 置位）。 }
    procedure AnswerConfirmAlways;
    function ListRecent: TSessionMetaArray;
    { P3-bptui：断点列表行文（管理表现状只读；忙态可读；ANote 即行文）。 }
    function BreakpointList(out ANote: string): Boolean;
    { P2-10 jobs slash 只读面（在表快照只读行文；忙态可读；
      空表即 'no background jobs'；行 `id state beat` 逗点拼接，
      与 BreakpointList 同形回显；末位追加，既有 GUID 不动）。 }
    function JobsList(out ANote: string): Boolean;
    { P3-panel row5：断点 cap 回执（本地窄口恒 True；daemon 面
      IdeCapsSupported().Breakpoint 另见 server CONTRACT §9.5；
      灰显判据取反，见 view.panel；末位追加，既有 GUID 不动）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵（TUI OnTick 每拍直驱：无前台 turn 时推进
      心跳 + 终态落轨一次；返回收割到的终态数；空表/无会话即 0，
      不抛。nil 会话只推心跳不落轨语义由 Tick 侧保证，本缝恒传
      当前绑定会话；fail-closed 逐分支）。 }
    function JobsTick: Integer;
    { R-B37：always 驾驶舱（与 IRunPort 同签名；组合口径一致）。 }
    function PermissionsList(out ANote: string): Boolean;
    function PermissionsClear(AIndex: Integer; out ANote: string): Boolean;
    { R-B42：远端结果镜像进本地表（ISnapshotPort 同签名）。 }
    function MirrorPermissions(const AKeys: array of string): Boolean;
    { R-B57：返回 False = 本地镜像失败（精确键超限），远端已清但本地仍留着
      旧 always 授权 —— 回执必须说明，否则用户以为撤销生效。 }
    function ClearPermissions: Boolean;
    { R-B51：项目层放宽规则的接受。AIndex=0 只列出待接受（ANote 为清单）；
      AIndex=-1 全部接受；AIndex>=1 接受第 n 条。成功后重装权限上下文，
      让规则立刻生效（不需重启）。 }
    function PermissionsAccept(AIndex: Integer; out ANote: string): Boolean;
    { R-B52：撤销项目层已接受规则。AIndex=0 列出已接受；-1 全部撤销；
      n 撤销第 n 条。撤销后规则立即失效（重装权限上下文）。 }
    function PermissionsRevoke(AIndex: Integer; out ANote: string): Boolean;
    function PendingProjectRules: TStringArray;
    { R-B54：项目 config 在运行期被改过就重读并重算待接受清单（指纹没变
      则零 IO）。AChanged=True = 清单确实变了，调用方据此提示。 }
    function RefreshProjectRules(out AChanged: Boolean): Boolean;
    { R-B55：按规则原文接受（审阅面板路径；只接受仍在待接受清单里的）。 }
    function PermissionsAcceptRules(const ARules: TStringArray;
      out ANote: string): Boolean;
    { R-B58：本项目已接受规则原文（可滚动面板数据源）。 }
    function PermissionsAcceptedRules: TStringArray;
  end;

  { T-24：MCP 只读状态窄口（与 ILoadPort 同形；数据源 = 本进程装配的
    store 快照；不触 wire、不起进程；多行文本以 #10 连接）。 }
  IMcpStatusPort = interface
    ['{7A1B2C3D-4E5F-4608-8A2B-0D1E2F304099}']
    { 每 server 一行：state/ready/connected/transport/tools/allow/command。 }
    function McpStatusNote: string;
    { 逐工具一行：server__tool + 描述（排除兼容 gateway `call`）。 }
    function McpToolsNote: string;
  end;

  { T-31：workflow 窄口（新增独立端口，IRunPort 签名不动）。
    读面 list/status 同步只读；run 异步提交（与 turn 共用忙态/取消/Esc
    打断）；完成回执经 TakeWorkflowResult 由 loop 每拍取走。全部不抛。 }
  IWorkflowPort = interface
    ['{7A1B2C3D-4E5F-4609-8A2B-0D1E2F304100}']
    { `workflow list`：规格目录扫描结果一行/条；空目录 = 共词空态。 }
    function WorkflowListNote: string;
    { `workflow status [name]`：当前会话最近一次（或指定 name）run 状态。 }
    function WorkflowStatusNote(const AName: string): string;
    { 提交一次异步 workflow run；忙/未装配/关闸/坏规格 = False + ANote。 }
    function StartWorkflowRun(const AName: string; out ANote: string): Boolean;
    { 完成后取走一次回执行文（True = 本次取到并已清空）。 }
    function TakeWorkflowResult(out ANote: string): Boolean;
  end;

  { T-32：rewind 窄口（新增独立端口，IRunPort 签名不动）。
    只读 user turn 计数 + 保留前 n turn 回滚（走 checkpoint RollbackTurns
    的 drop_messages 语义；生产桥无 checkpoint host → 轨迹回滚）。
    守卫：无会话/忙/越界/无可回滚 = False + ANote；全部不抛。 }
  IRewindPort = interface
    ['{7A1B2C3D-4E5F-460A-8A2B-0D1E2F304101}']
    { 当前绑定会话的 user 消息数（无会话 = 0）。 }
    function RewindUserTurns: Integer;
    { 保留前 ATurn 个 user turn（0 = 丢弃全部 turn）。 }
    function RewindToTurn(ATurn: Integer; out ANote: string): Boolean;
  end;

  { t09 折叠窄口：折叠 Id 取回/写回；失败静默不崩。 }
  IFoldPort = interface
    ['{7A1B2C3D-4E5F-4603-8A2B-0D1E2F304093}']
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
  end;

  { T4.6 编辑器导航态窄口：会话桶 editor-nav.json 的纯 JSON 读/写。
    与 IFoldPort 同桥实现（loop 由 IFoldPort.QI 取得，缺席即 fail-soft 无操作）；
    读侧换绑时由桥的 bound set 装载一次，写侧经 TLoopFoldSync 指纹 diff。 }
  INavPort = interface
    ['{7A1B2C3D-4E5F-4607-8A2B-0D1E2F304097}']
    function LoadNavStateJson: string;
    function SaveNavStateJson(const AJson: string): Boolean;
  end;

  { t09 工作区窄口：IWorkspaceRead 只读仓储 + 目录/状态/根；只读不抛。 }
  IWorkspacePort = interface(IWorkspaceRead)
    ['{7A1B2C3D-4E5F-4604-8A2B-0D1E2F304094}']
    function ListDir(const ABase: string): TDirEntryArray;
    { FM-J：最近一次 ListDir 是否命中 IO 失败（fail-soft 空回时置位；
      单线程 loop 即查即用；成功调用清零）。 }
    function ListDirFailed: Boolean;
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    property SessionRoot: string read GetSessionRoot;
    property SessionHome: string read GetSessionHome;
    { E2-T1 只读面：按 ACap 字节帽读文件文本（先查 size，超帽即 tfrTooLarge
      且不读入内存）；UTF-8 合法性与 NUL 探测同回包；不抛（ANote 载诊断
      文本，空即无注；AByteLen 为实际读回字节数，tfrOk 外恒回实际观测值）。 }
    function ReadFileText(const APath: string; ACap: Int64; out AText: string;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote: string): TuiFileReadStatus;
    { E3-T7-α 文件指纹：单次 stat 回 size + mtime（纳秒）；缺失/目录/异常
      → False（调用方据此判「消失/不可读」，节流与裁决在 loop 侧）。 }
    function StatFile(const APath: string; out ASize, AMTime: Int64): Boolean;
    { E3-T7-α 外部变更观察适配（core fs.watch；裁决=采纳，见 CONTRACT
      §E1.6）：注册单文件观察（幂等：已注册直接 True）；路径缺失或 watcher
      不可用 → False（调用方按「无观察」继续，节流 stat 兜底在 loop 侧，不抛）。 }
    function WatchAdd(const APath: string): Boolean;
    { 非阻塞轮询（core Poll 超时 0，由既有 tick 驱动，零新线程）：无事件
      → False；有事件 → True + 路径 + 主类型。积压事件逐次 tick 取完。 }
    function WatchPoll(out APath: string; out AKind: TTuiWatchKind): Boolean;
    { 注销观察（未注册 = no-op）；关页/换文件时调用，幂等。 }
    procedure WatchRemove(const APath: string);
  end;

  { S45b 左栏折叠窄口：折叠项目键取回 + 规范 JSON 落盘（工作区桶，跨会话）。
    写侧收 JSON：reducer 已用 foldpersist 纯 codec 归一 + 序列化，桥只管 I/O；
    折叠是用户动作，事件驱动落盘，tick 泵零开销。失败静默不崩。 }
  ITreeFoldPort = interface
    ['{7A1B2C3D-4E5F-4606-8A2B-0D1E2F304096}']
    function TakeTreeFoldKeys: TuiFoldIdArray;
    function SaveTreeFoldJson(const AJson: string): Boolean;
  end;

  { P2-167 折叠告警窄口（可选；缺席即无提示，旧 Fake 零改）。
    折叠缓存是 fail-soft 的：坏文件/超帽/IO 失败都**不崩不弹**，但完全静默
    等于用户看不到「折叠态没恢复」。本口把桥内累计计数按**边沿**交付一次
    （取走即清空），loop 每拍泵一次 → 状态行提示。零值零噪音：无新告警即 ''。 }
  IFoldWarnPort = interface
    ['{7A1B2C3D-4E5F-4611-8A2B-0D1E2F304102}']
    { 自上次取走以来新增的告警行文；'' = 无新增（全零）。取走即清空。 }
    function TakeFoldWarnNote: string;
  end;

  { T-14 加载窄口：会话装载相位 + 完成回执 + 异步换绑发起。
    Loop 经本口把换绑（`-r` / 新建 / `/resume` 选中）移出 UI 线程：
    Begin* 只置相位并投递池任务，立即返回；UI 每拍 TakeLoadCompletion
    取完成回执，加载中保持 16ms 快拍（首帧可见 loading 态、键入不冻结）。
    同步 IRunPort.ResumeSession/NewSession 保留为无本口时的兼容路径
    （测试与旧装配点）。 }
  TTuiLoadPhase = (tlpIdle, tlpLoading, tlpReady, tlpFailed);
  ILoadPort = interface
    ['{7A1B2C3D-4E5F-4607-8A2B-0D1E2F304098}']
    function LoadPhase: TTuiLoadPhase;
    function LoadNote: string;
    { 完成回执（ready/failed 各交付一次；交付后相位回落 idle）。
      返回 True 即 APhase/ANote 有效。 }
    function TakeLoadCompletion(out APhase: TTuiLoadPhase;
      out ANote: string): Boolean;
    { 异步换绑：忙/正在加载/销毁中即 False（调用方回执忙，不排队）。
      空 Id 的 BeginResumeSession 同 False；新建走 BeginNewSession。 }
    function BeginResumeSession(const AId: string): Boolean;
    function BeginNewSession: Boolean;
  end;

  { t09 COMPAT：旧组合别名一版（deprecated；新代码直用四窄口）。
    T4 去向：删除，REMOVAL_IN 0.2.0（见 docs/tui/view-ruling.md COMPAT 删版号节）。
    FPC 单继承限制：此处为全量方法组合接口（四窄口并集），非多重继承。 }
  IRuntimePort = interface
    ['{7A1B2C3D-4E5F-4605-8A2B-0D1E2F304095}']
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    procedure Quit;
    function GetQuitRequested: Boolean;
    property QuitRequested: Boolean read GetQuitRequested;
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    function PollConfirm(out ATool, AReason: string): Boolean;
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    { F-F：always 批准应答（同批准 + Always 置位）。 }
    procedure AnswerConfirmAlways;
    function ListRecent: TSessionMetaArray;
    { P3-bptui：断点面二法（IRunPort/ISnapshotPort 同签名；组合口径一致；
      P2-47 加显式 enabled 入口；P2-61 删恒启用旧别名）。 }
    function BreakpointSetEnabled(const ATool, AInput: string;
      AEnabled: Boolean; out ANote: string): Boolean;
    function BreakpointClear(const AId: string;
      out ANote: string): Boolean;
    function BreakpointList(out ANote: string): Boolean;
    { P2-10 jobs slash 只读面（ISnapshotPort 同签名；组合口径一致）。 }
    function JobsList(out ANote: string): Boolean;
    { P3-panel row5：cap 回执（ISnapshotPort 同签名；组合口径一致）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵（ISnapshotPort 同签名；组合口径一致）。 }
    function JobsTick: Integer;
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function RepoDiscover(const AStartPath: string): string;
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
    function ListDir(const ABase: string): TDirEntryArray;
    { FM-J：同 IWorkspacePort.ListDirFailed（组合口径一致）。 }
    function ListDirFailed: Boolean;
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    property SessionRoot: string read GetSessionRoot;
    property SessionHome: string read GetSessionHome;
    { E2-T1 三法（`IWorkspacePort.ReadFileText` / `IRunPort.FileSave` /
      `IRunPort.ExternalEditRun` 同签名；组合口径一致）。 }
    function ReadFileText(const APath: string; ACap: Int64; out AText: string;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote: string): TuiFileReadStatus;
    function FileSave(const APath, AText: string; out ANote: string): Boolean;
    function ExternalEditRun(const APath, ASeedText: string; ACap: Int64;
      out ANewText: string; out AExitCode: Integer;
      out AStale, ANewOverCap, ANewBad: Boolean;
      out ANote: string): Boolean;
  end deprecated 'use IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort (REMOVAL_IN 0.2.0)';

{ P3-bptui 断点桥回执 note 文本单源（P2-67：桥 10 处 + 桩 1 处手写字面
  同值多写，改词须多改；本节 6 常量唯一文本环，桥/桩/门测同词消费；
  server agent 同形英文短语另见 server CONTRACT §9.5，跨层不互引）。 }
const
  TuiBpNoteUsageToolRequired = 'usage: tool is required';
  TuiBpNoteTableBusy = 'breakpoint table busy (turn in flight)';
  TuiBpNoteTableShed = 'server busy; breakpoint table shed (retryable)';
  TuiBpNoteSetPrefix = 'breakpoint set: ';
  TuiBpNoteClearedPrefix = 'breakpoint cleared: ';
  TuiBpNoteAbsent = 'absent (idempotent)';

{ P3-bptui：efBreakpointSet 载荷编解码单源（'tool'#10'input'#10'on|off'，
  BuildEx 装配 / ParseEx 解析；tool 为标识恒不含 #10，input 原文直通可含
  #10（末段定位）；tool 空即 False。picker 侧装配、loop 侧解析、桥侧消费
  三方同源，不各自切串。
  P2-49 三段形（'tool'#10'input'#10'on|off'）：input 恒末段（可含 #10，
  故解析取首个与末个 #10 定位 tool/enabled）；旧二段恒 on 兼容；
  P2-52 双键路全显式（Enter=BuildEx(True)/Space=BuildEx(False)）。
  P2-53 旧二段构造器删除（Build/Parse 零生产调用，tests 已迁显式形；
  线上旧二段仍由 ParseEx 兼容读，不再有旧形生产者）。 }
function TuiBreakpointSetPayloadBuildEx(const ATool, AInput: string;
  AEnabled: Boolean): string;
function TuiBreakpointSetPayloadParseEx(const APayload: string;
  out ATool, AInput: string; out AEnabled: Boolean): Boolean;
{ P2-13 jobs 在表行文单源（TUI slash 回显与 daemon 跟随同文）：
  wire 形 `{"jobs":[...]}` 经本函数解析行（id/state/beat 三键齐且
  类型对，recorded 不上行文；坏形即 False）→ 行文单源
  `TuiJobsRowsNote` 拼串。空表即 'no background jobs'。
  P2-14 收敛：桥 `JobsList` 同一单源消费（快照 → 行数组 →
  `TuiJobsRowsNote`），同文由 `test_loop jobs bridge single source` 钉住。 }
function TuiJobsNoteOf(const AResultJson: string; out ANote: string): Boolean;
{ P2-14 jobs 在表行渲染单源（纯函数；行 `id state beat` 逗点拼接；
  空数组即 'no background jobs'；不抛）：桥本地行文与 daemon 跟随
  行文唯一文本环，解析/快照两路只备行数组。 }
function TuiJobsRowsNote(const ARows: array of TUiJobRow): string;
{ P2-24 断点在表行文单源（TUI slash 回显与 daemon 跟随同文）：
  wire 形 `{"breakpoints":[...]}` 经本函数解析行（id/enabled/key 三键齐且
  类型对；key 不上行文，行文与桥 `BreakpointList` 同 `id on|off` 形；
  显示词经 runtime.breakpoint.BreakpointEnabledStateText 单源（P2-58）；
  坏形即 False）→ 行文拼串。空表即 'no breakpoints'。 }
function TuiBreakpointListNoteOf(const AResultJson: string;
  out ANote: string): Boolean;

{ R-B40：单条 always 键的人类可读形态（纯函数）。
  - `exec:<prefix>`        → `Exec · <prefix>`
  - `always:<tool>:<x>`    → `<Tool> · <x>`（x = 路径/host/工具名）
  - 其他（未来键形）        → 原样
  工具名按已知表做展示名映射（writefile → WriteFile），未知保持原样。
  空键 → ''。 }
function TuiPermissionEntryText(const AKey: string): string;
{ R-B37/R-B40：always 驾驶舱行文单源（本会话表；序号从 1 起便于
  `/permissions clear <n>`）。每条 = `[n] <人类可读条目>`；空表给明确
  空态；只列 Always=True（精确键不属 always 域）。 }
{ R-B41：带来源前缀的行文（远端腿可判别——本地与远端空表都写
  `no session always grants`，没有来源标记时“走了远端”是不可证伪的）。
  APrefix 为空即本地原样。 }
function TuiPermissionsNoteFrom(const AKeys: array of string;
  const APrefix: string): string;
function TuiPermissionsNote(const AKeys: array of string): string;
{ R-B41：daemon `{"grants":[...]}` 解析（坏形 False；空数组合法=空态）。 }
function TuiPermissionsGrantsOf(const AResultJson: string;
  out AKeys: TStringArray): Boolean;
{ R-B41：daemon clear 回执 `{"removed":n}` 解析（坏形 False）。 }
function TuiPermissionsRemovedOf(const AResultJson: string;
  out ARemoved: Integer): Boolean;
{ R-B51：项目层有「待用户接受」的放宽规则时的启动提示（纯函数）。
  必需——规则被静默剔除时用户完全看不出「这个项目本想放宽 X」，
  会误以为项目没配或工具坏了。ABad 为规则条数；0 → ''（不打扰）。 }
function TuiProjectRulesPendingText(ACount: Integer): string;
{ R-B53：授权前审阅面板的正文（纯函数）。逐条给**完整**规则原文——状态栏
  那行会被 `…` 按显示列截断，不能作为授权依据；同时写清后果（写本机、
  重启仍生效、如何撤销），因为这是一条跨会话的持久放行。 }
{ R-B58：项目权限区的常驻文案**合成单源**。两块信息互斥且有优先级：
  ①最近一次操作结果（accepted/revoked N 条）——安全状态刚变，必须让用户
    能回头看到；原先走 CopyHint（2 秒）实测 3 秒后完全消失，等于没回执。
  ②待接受提示（项目想放宽 N 条）——待决状态，直到用户处理。
  结果优先：刚做完操作时，用户最需要确认的就是「刚才那下生效了吗」。
  两者都空 → ''（零扰动）。 }
{ R-B58：已接受规则面板的正文（纯函数）。逐条给完整原文 + 用法提示，
  因为状态栏那行会把列表截断（实测 12 条只显示 5 条）。 }
{ R-B58：`/permissions revoke`（裸词）该不该开可滚动面板。
  下沉为纯函数是为了**可测**：状态栏路径会截断列表（实测 12 条只显示 5 条），
  用户看不到后面的条目就无从用 `revoke <n>` 定位。判定放在这里，门测直接
  测它，不必假冒整条 slash 分派链路。返回 True = 走面板。 }
function TuiPermissionsRevokeWantsPanel(const AArg: string): Boolean;
function TuiAcceptedReviewRows(const ARules: TStringArray): TStringArray;
function TuiProjectNoteCompose(const ALastResult: string;
  APendingCount: Integer): string;
function TuiPermReviewRows(const ARules: TStringArray): TStringArray;
{ R-B55：审阅面板「按原文接受」载荷的形态前缀。原文形态带它，从而让
  「原文 / 索引」两种载荷自识别，不必靠规则词法去猜（本层刻意不依赖
  workspace.permission），坏载荷（如 'bogus'）仍按「当列出处理」的旧语义。 }
const
  kPermReviewPayloadTag = 'rules'#10;
{ 编：用户**实际看过**的规则原文清单 → 载荷（Tag + #10 连接）。
  为什么不能只传索引/'all'：面板开着时项目配置可能又变（R-B54 让 accept
  之前会同步磁盘）。只凭索引提交的话——新增在后会把用户没审阅过的规则
  一起接受；删除在前则索引指向的已不是他看过的那条。实测：面板显示 2 条、
  期间新增 `rm -rf /`，按 Enter 落盘 3 条，把审阅作废。 }
function TuiPermReviewPayloadBuild(const ARules: TStringArray): string;
{ 解：载荷 → 规则原文清单（不认 Tag 也照解，容错）。 }
function TuiPermReviewPayloadParse(const APayload: string): TStringArray;
{ 判：是否「按原文」形态（带 Tag 前缀）。 }
function TuiPermReviewPayloadIsList(const APayload: string): Boolean;
{ 解析 `/permissions` 子式：''/'list' → (plList,0)；'clear all' → (plClear,0)；
  'clear <n>' → (plClear,n)；其余 False（调用方回用法行）。 }
type
  { R-B51：plAccept = `/permissions accept [all|<n>]`（项目层放宽规则接受）。 }
  { R-B52：plRevoke = `/permissions revoke [<n>|all]`（撤销项目层已接受）。 }
  TTuiPermissionsOp = (plList, plClear, plAccept, plRevoke);
function TuiPermissionsArgsParse(const AArgs: string;
  out AOp: TTuiPermissionsOp; out AIndex: Integer): Boolean;

implementation

{ P2-49 三段载荷实现（见上注；input 恒末段定位：首个 #10 前为 tool，
  末个 #10 后为 on|off 位（仅 'off' 即 False，其余缺省 True）；
  无末位即旧二段恒 on；tool 空恒 False）。
  P2-59 载荷位单源（经 runtime.breakpoint.BreakpointEnabledStateText，
  与 ListNote/面板行/跟随读同词，不手写 on|off 字面）。 }
function TuiBreakpointSetPayloadBuildEx(const ATool, AInput: string;
  AEnabled: Boolean): string;
begin
  Result := ATool + #10 + AInput + #10 +
    BreakpointEnabledStateText(AEnabled);
end;

function TuiBreakpointSetPayloadParseEx(const APayload: string;
  out ATool, AInput: string; out AEnabled: Boolean): Boolean;
var
  I, J: Integer;
  LBit: string;
begin
  ATool := '';
  AInput := '';
  AEnabled := True;
  Result := False;
  I := System.Pos(#10, APayload);
  if I <= 1 then
    Exit;
  ATool := System.Copy(APayload, 1, I - 1);
  J := System.Length(APayload);
  while (J > I) and (APayload[J] <> #10) do
    Dec(J);
  if J <= I then
  begin
    { 旧二段形：input 直通余串，恒 on。 }
    AInput := System.Copy(APayload, I + 1, System.Length(APayload));
    Result := True;
    Exit;
  end;
  LBit := System.Copy(APayload, J + 1, System.Length(APayload));
  if (LBit <> BreakpointEnabledStateText(True)) and
    (LBit <> BreakpointEnabledStateText(False)) then
  begin
    { 末段非位即 input 含 #10 的旧二段：余串直通，恒 on。 }
    AInput := System.Copy(APayload, I + 1, System.Length(APayload));
    Result := True;
    Exit;
  end;
  AEnabled := LBit = BreakpointEnabledStateText(True);
  AInput := System.Copy(APayload, I + 1, J - I - 1);
  Result := True;
end;

{ P2-13 jobs 在表行文实现（见上注；桥 `JobsList` 同一单源消费，
  P2-14 起桥侧快照经行数组调 `TuiJobsRowsNote` 行文）。 }
function TuiJobsNoteOf(const AResultJson: string; out ANote: string): Boolean;
var
  Doc: IJsonDocument;
  Root, L, Item, IdV, StateV, BeatV: TJsonValue;
  I: Integer;
  LRows: TUiJobRowArray;
begin
  ANote := '';
  Result := False;
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  L := Root.ObjectGet('jobs');
  if not (L.IsValid and (L.Kind = jnkArray)) then
    Exit;
  SetLength(LRows, Integer(L.ArrayLen));
  for I := 0 to Integer(L.ArrayLen) - 1 do
  begin
    Item := L.ArrayGet(I);
    if not Item.IsObject then
      Exit;
    IdV := Item.ObjectGet('id');
    StateV := Item.ObjectGet('state');
    BeatV := Item.ObjectGet('beat');
    if not (IdV.IsValid and (IdV.Kind = jnkString)) then
      Exit;
    if not (StateV.IsValid and (StateV.Kind = jnkString)) then
      Exit;
    if not (BeatV.IsValid and (BeatV.Kind = jnkInt)) then
      Exit;
    LRows[I].Id := IdV.AsStr.ToString;
    LRows[I].State := StateV.AsStr.ToString;
    LRows[I].Beat := BeatV.AsInt;
  end;
  ANote := TuiJobsRowsNote(LRows);
  Result := True;
end;

{ P2-14 jobs 在表行渲染单源实现（见上注；唯一 `id state beat`
  逗点拼接文本环）。 }
function TuiPermissionEntryText(const AKey: string): string;
var
  L: string;
  LP: Integer;
  LTool, LScope: string;

  function ToolDisplay(const AName: string): string;
  begin
    if AName = 'writefile' then Exit('WriteFile');
    if AName = 'readfile' then Exit('ReadFile');
    if AName = 'listdir' then Exit('ListDir');
    if AName = 'applypatch' then Exit('ApplyPatch');
    if AName = 'grep' then Exit('Grep');
    if AName = 'glob' then Exit('Glob');
    if AName = 'fetchurl' then Exit('FetchUrl');
    Result := AName;
  end;

begin
  Result := AKey;
  L := AKey;
  if L = '' then
    Exit('');
  if System.Copy(L, 1, 5) = 'exec:' then
    Exit('Exec · ' + System.Copy(L, 6, MaxInt));
  if System.Copy(L, 1, 7) <> 'always:' then
    Exit;
  L := System.Copy(L, 8, MaxInt);
  LP := Pos(':', L);
  if LP = 0 then
    Exit;
  LTool := System.Copy(L, 1, LP - 1);
  LScope := System.Copy(L, LP + 1, MaxInt);
  Result := ToolDisplay(LTool) + ' · ' + LScope;
end;

function TuiPermissionsNoteFrom(const AKeys: array of string;
  const APrefix: string): string;
var
  I: Integer;
begin
  if System.Length(AKeys) = 0 then
  begin
    if APrefix <> '' then
      Exit(APrefix + ' no session always grants');
    Exit('no session always grants');
  end;
  Result := '';
  if APrefix <> '' then
    Result := APrefix + ' ';
  for I := 0 to System.Length(AKeys) - 1 do
  begin
    if I > 0 then
      Result := Result + ' · ';
    Result := Result + '[' + IntToStr(I + 1) + '] ' +
      TuiPermissionEntryText(AKeys[I]);
  end;
  Result := Result + ' | /permissions clear <n|all>';
end;

function TuiPermissionsNote(const AKeys: array of string): string;
begin
  Result := TuiPermissionsNoteFrom(AKeys, '');
end;

function TuiPermissionsGrantsOf(const AResultJson: string;
  out AKeys: TStringArray): Boolean;
var
  Doc: IJsonDocument;
  V, Item: TJsonValue;
  I, N: Integer;
begin
  AKeys := nil;
  Result := False;
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  if not Doc.Root.IsObject then
    Exit;
  V := Doc.Root.ObjectGet('grants');
  if not (V.IsValid and (V.Kind = jnkArray)) then
    Exit;
  N := 0;
  for I := 0 to Integer(V.ArrayLen) - 1 do
  begin
    Item := V.ArrayGet(I);
    if not (Item.IsValid and (Item.Kind = jnkString)) then
      Exit;
    System.SetLength(AKeys, N + 1);
    AKeys[N] := Item.AsStr.ToString;
    Inc(N);
  end;
  Result := True;
end;

function TuiPermissionsRemovedOf(const AResultJson: string;
  out ARemoved: Integer): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  ARemoved := 0;
  Result := False;
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  if not Doc.Root.IsObject then
    Exit;
  V := Doc.Root.ObjectGet('removed');
  if not (V.IsValid and (V.Kind = jnkInt)) then
    Exit;
  ARemoved := V.AsInt;
  Result := True;
end;

function TuiProjectRulesPendingText(ACount: Integer): string;
begin
  if ACount <= 0 then
    Exit('');
  Result := 'project wants to widen ' + IntToStr(ACount) +
    ' rule(s); run /permissions accept to review';
end;

function TuiPermissionsRevokeWantsPanel(const AArg: string): Boolean;
begin
  { 只有裸词（列出）走面板；`revoke all` / `revoke <n>` 是动作，走原路。 }
  Result := Trim(AArg) = 'revoke';
end;

function TuiAcceptedReviewRows(const ARules: TStringArray): TStringArray;
var
  I, N: Integer;

  procedure Add(const S: string);
  begin
    System.SetLength(Result, N + 1);
    Result[N] := S;
    Inc(N);
  end;

begin
  Result := nil;
  N := 0;
  if System.Length(ARules) = 0 then
    Exit;
  Add('本项目已被接受的放宽规则（写入本机，重启仍生效）：');
  Add('');
  for I := 0 to System.Length(ARules) - 1 do
  begin
    Add('  [' + IntToStr(I + 1) + '] ' + ARules[I]);
    if I < System.Length(ARules) - 1 then
      Add('');
  end;
  Add('');
  Add('撤销单条：/permissions revoke <n>');
  Add('撤销全部：/permissions revoke all');
  Add('Esc 关闭（只是查看，不改任何东西）');
end;

function TuiProjectNoteCompose(const ALastResult: string;
  APendingCount: Integer): string;
begin
  if Trim(ALastResult) <> '' then
    Exit(ALastResult);
  Result := TuiProjectRulesPendingText(APendingCount);
end;

function TuiPermReviewRows(const ARules: TStringArray): TStringArray;
var
  I, N: Integer;

  procedure Add(const S: string);
  begin
    System.SetLength(Result, N + 1);
    Result[N] := S;
    Inc(N);
  end;

begin
  Result := nil;
  N := 0;
  if System.Length(ARules) = 0 then
    Exit;
  { 正文第一段：这是哪来的、同不同意之后会发生什么。放在规则之前，因为
    用户要先知道自己在决定什么，再去看具体条目。 }
  Add('项目配置 .code888/config.toml 请求放宽以下权限：');
  Add('');
  for I := 0 to System.Length(ARules) - 1 do
  begin
    { 始终带编号：即使只有一条，也便于用户在回执里对照「第 n 条」，
      不必猜「这条到底是哪一个」。 }
    Add('  [' + IntToStr(I + 1) + '] ' + ARules[I]);
    { 规则原文之后空一行：单条规则可能很长，紧贴下一条会读不出边界。 }
    if I < System.Length(ARules) - 1 then
      Add('');
  end;
  Add('');
  Add('接受后：写入本机 <code888 home>/project-accepts.json，');
  Add('重启仍然生效（跨会话持久放行，不是只批准这一轮）。');
  Add('不接受：这些规则继续被剔除，项目里的收紧规则照旧生效。');
  Add('');
  Add('随时可撤销：/permissions revoke');
end;

function TuiPermReviewPayloadBuild(const ARules: TStringArray): string;
var
  I: Integer;
begin
  { Tag 前缀 + #10 连接：前缀让形态自识别（不靠词法猜），#10 是无歧义
    分隔（规则原文只产单行，不需要转义）。 }
  Result := kPermReviewPayloadTag;
  for I := 0 to High(ARules) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + ARules[I];
  end;
end;

function TuiPermReviewPayloadParse(const APayload: string): TStringArray;
var
  LRest, L: string;
  P, N: Integer;
begin
  Result := nil;
  N := 0;
  LRest := APayload;
  { 容错：带不带 Tag 都能解（调用方可能只传裸清单）。 }
  if System.Copy(LRest, 1, System.Length(kPermReviewPayloadTag))
    = kPermReviewPayloadTag then
    LRest := System.Copy(LRest,
      System.Length(kPermReviewPayloadTag) + 1, MaxInt);
  while LRest <> '' do
  begin
    P := Pos(#10, LRest);
    if P = 0 then
    begin
      L := LRest;
      LRest := '';
    end
    else
    begin
      L := System.Copy(LRest, 1, P - 1);
      LRest := System.Copy(LRest, P + 1, MaxInt);
    end;
    if L <> '' then
    begin
      System.SetLength(Result, N + 1);
      Result[N] := L;
      Inc(N);
    end;
  end;
end;

function TuiPermReviewPayloadIsList(const APayload: string): Boolean;
begin
  { 形态判定不依赖规则词法，只看 Tag。这样 'bogus' 之类坏载荷仍按
    「当列出处理」的旧语义走，不会被误当原文提交后静默 no-op。 }
  Result := System.Copy(APayload, 1, System.Length(kPermReviewPayloadTag))
    = kPermReviewPayloadTag;
end;

function TuiPermissionsArgsParse(const AArgs: string;
  out AOp: TTuiPermissionsOp; out AIndex: Integer): Boolean;
var
  L, LSub, LNum: string;
  LPS: Integer;
  LN: Integer;
begin
  AOp := plList;
  AIndex := 0;
  L := Trim(AArgs);
  if (L = '') or (L = 'list') then
    Exit(True);
  { R-B51：`accept` 无参 = 只列出待接受；`accept all` = 全部接受；
    `accept <n>` = 接受第 n 条。 }
  if L = 'accept' then
  begin
    AOp := plAccept;
    Exit(True);
  end;
  if L = 'revoke' then
  begin
    AOp := plRevoke;
    Exit(True);
  end;
  { 两段式语法单源：`clear|accept` + (`all` | n)。多余段一律拒。 }
  LPS := Pos(' ', L);
  if LPS = 0 then
    Exit(False);
  LSub := Copy(L, 1, LPS - 1);
  LNum := Trim(Copy(L, LPS + 1, MaxInt));
  if (LSub <> 'clear') and (LSub <> 'accept') and (LSub <> 'revoke') then
    Exit(False);
  if Pos(' ', LNum) > 0 then
    Exit(False);
  if LSub = 'clear' then
    AOp := plClear
  else if LSub = 'revoke' then
    AOp := plRevoke
  else
    AOp := plAccept;
  if LNum = 'all' then
    Exit(True);
  if not TryStrToInt(LNum, LN) or (LN < 1) then
    Exit(False);
  AIndex := LN;
  Result := True;
end;

function TuiJobsRowsNote(const ARows: array of TUiJobRow): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(ARows) do
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + ARows[I].Id + ' ' + ARows[I].State + ' ' +
      IntToStr(ARows[I].Beat);
  end;
  if Result = '' then
    Result := JobsEmptyNoteText;
end;

{ P2-24 断点在表行文实现（见上注；行文与桥 `BreakpointListNote`
  同 `id on|off` 形，key 不上行文——面板行/parser 同形消费；
  P2-58 显示词单源：经 runtime.breakpoint.BreakpointEnabledStateText，
  与 ListNote/面板行同词，不手写 on|off 分支）。 }
function TuiBreakpointListNoteOf(const AResultJson: string;
  out ANote: string): Boolean;
var
  Doc: IJsonDocument;
  Root, L, Item, IdV, EnV, KeyV: TJsonValue;
  I: Integer;
begin
  ANote := '';
  Result := False;
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  L := Root.ObjectGet('breakpoints');
  if not (L.IsValid and (L.Kind = jnkArray)) then
    Exit;
  for I := 0 to Integer(L.ArrayLen) - 1 do
  begin
    Item := L.ArrayGet(I);
    if not Item.IsObject then
      Exit;
    IdV := Item.ObjectGet('id');
    EnV := Item.ObjectGet('enabled');
    KeyV := Item.ObjectGet('key');
    if not (IdV.IsValid and (IdV.Kind = jnkString)) then
      Exit;
    if not (EnV.IsValid and EnV.IsBool) then
      Exit;
    if not (KeyV.IsValid and (KeyV.Kind = jnkString)) then
      Exit;
    if ANote <> '' then
      ANote := ANote + ', ';
    ANote := ANote + IdV.AsStr.ToString + ' ' +
      BreakpointEnabledStateText(EnV.AsBool);
  end;
  if ANote = '' then
    ANote := BreakpointEmptyNoteText;
  Result := True;
end;

end.
