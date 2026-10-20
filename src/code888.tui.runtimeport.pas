unit code888.tui.runtimeport;

{**
 * M13 S23 — TRuntimeBridge：IRuntimePort 真实现（薄编排门面）。
 * 内聚分组下沉 cells（快照/流尾/confirm/折叠/多根/优化/工作区值面）；
 * 桥内仅持锁编排 + 会话装配 + 守卫链，不自建磁盘语义。
 *
 * UI 主循环与池任务线程通过「快照镜像」交换数据（docs/tui/EVENTLOOP.md §3-4）：
 *   - turn 线程热路径：每 delta → AppendStreamDelta（流分段增量 + State 轻跟进 +
 *     SnapshotTouch bump，无锁内 GetState 全量快照；GetState 锁外取只走边界）
 *   - turn 边界/装配：SetMirror（GetState 锁外取 + 锁内引用换出 + 原子发布）
 *   - UI 线程：PollSnapshot（无锁快查无推新即返，有推新 → 持短锁换出）
 *   - Cancel：RequestCancel（原子置态 + 打断 token；磁盘事件 turn 线程落）
 *   - Destroy：RequestCancel + 10s join，超时记因后继续阻塞等收束再释放（不抛，不放弃）
 * 线程安全：session.FMessages 从不原位改写（P8）→ 快照数组引用零拷贝安全；
 *           其余字段全部在互斥锁内整体赋值。
 * 禁止 uses FPC SysUtils。
 *}

{$mode objfpc}{$H+}

interface

uses
  { 接口声明仅需门面 + 端口 + 同步/线程/目录条目/git 句柄；
    fs/path/git 实现、errors/encoding/exception/text.conv 均为体-only，
    已下沉至 implementation（收敛 interface 直连面，IRuntimePort 为唯一消费缝） }
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread,
  nextpas.core.fs.base, { ListDir 签名公开 TDirEntryArray，接口必需 }
  nextpas.core.fs.dir,
  nextpas.core.git.intf,
  code888.protocol,
  code888.session,
  code888.runtime,
  code888.runtime.breakpoint,
  code888.tui.port,
  code888.tui.runtimeport.cells;

type
  { M7×D19 刀 3：工作树恢复状态（UI 状态条展示面；bridge 每次装配后更新）
    快照面类型由端口统一导出，桥实现复用端口定义保证 IRuntimePort 一致 }
  TTuiWorkspaceInfo = code888.tui.port.TTuiWorkspaceInfo;
  TStreamPhase = code888.tui.port.TStreamPhase;

  { t14b 桥错误面可观测：TUI 本地分类码（不改 runtime/provider 转圈逻辑；
    仅桥内 turn/optimize 失败分类 + 内存日志；热路径零新增分配。
    P1 显式记因：tbeConfirmTimeout=confirm 120s 硬超时 fail-closed；
    tbeDestroyJoinTimeout=Destroy 10s join 超时记因后继续阻塞等收束（只记因不抛，不放弃）） }
  TTuiBridgeErr = (tbeNone, tbeTurnCore, tbeTurnUnknown, tbeFinishCore,
    tbeOptimizeNoRuntime, tbeOptimizeFailed, tbeOptimizeException,
    tbeConfirmTimeout, tbeDestroyJoinTimeout);

  { 运行时桥：IRuntimePort 真实现 + UI 侧轮询入口 }
  TRuntimeBridge = class(TInterfacedObject, IRunPort, ISnapshotPort, IFoldPort,
    ITreeFoldPort, IWorkspacePort, IWorkspaceRead, IRuntimePort)
  private
    FHome: string;
    FRoot: string;
    FSession: TSession;
    FRuntime: TRuntime;
    { 工作区分组 cell（M7×D19 刀 3+4：派生面收敛于 cells.TWorkspaceView） }
    FWork: TWorkspaceView;
    { 装配 config 不透明引用（不 owns；经 runtime 门面消费，零拷贝引用） }
    FConfig: TObject;
    { M7×D19 刀 8: 信任档位确认后的生效档位覆盖（''=不覆盖；
      constructor 传入——workspace/full-access 拒绝确认 → 降级 read-only，
      首帧 NewBound 即按确认结果装配） }
    FProfileOverride: string;
    { T-23：CLI 显式模型/强度（空=沿会话 meta/provider 缺省；NewBound
      在装配前落 meta，装配时由簇统一下发） }
    FInitialModel: string;
    FInitialEffort: string;
    FLock: INativeMutex;
    { 快照镜像 + 流尾分组（cells：锁内换引用 + 版本++；零拷贝） }
    FMirror: TSnapshotMirror;
    FStream: TStreamTail;
    FBusy: Boolean;
    FError: string;
    FErrCode: TTuiBridgeErr;
    FErrLog: array of string;
    FErrCount: Integer;
    { FM-J：最近一次 ListDir 的 IO 失败粘滞（成功清零；loop 即查即用）。 }
    FListDirFailed: Boolean;
    FQuit: Boolean;
    FPool: IThreadPool;
    { 优化通道分组（S33b：独立版本队列，不占 turn 锁；provider 由 runtime 持有） }
    FOpt: TOptCell;
    { 折叠分组（S41：NewBound 读一次 + 写回同步） }
    FFold: TFoldCache;
    { 左栏折叠态分组（S45b：工作区桶、跨会话恒定，故读一次即可；
      写回由 efTreeFoldSave 驱动，每次折叠动作一次） }
    FTreeFold: TFoldCache;
    { confirm 值面分组（B3a：事件句柄留桥内，问询值面交 cells） }
    FConfirmEvent: IEvent;
    FConfirm: TConfirmBox;
    { P1 Destroy 显式记因：join 超时降级原因串（destructor 内短锁记录，
      UI/日志经 DestroyNote/LastErrorCode 可读；''=正常 join；不抛） }
    FDestroyNote: string;
    { K93：多根项目注册表（launch 装配一次；构建后只读=无锁安全；
      nil=未装配 → move fail-closed False） }
    FRegistry: TProjectRegistry;
    FGitMgr: IGitManager;   { K99：变更随迁三段式的 git 面（SetProjectRoots 装配） }
    { P3-bptui：本地断点管理表（TUI 单进程面；server 表是 daemon 面，
      两表不共享——TUI 直连本地 runtime，设点即推送 SetBreakpoints；
      忙态/无会话/坏参 fail-closed False + ANote，不抛）。 }
    FBp: TBreakpointRegistry;
    { Seams: NewBound/LoadUiFoldCache/SetMirror = binding + mirror;
      ResolvePendingConfirm/RunTurnAsync/FinishTurn = turn;
      RunOptimizeOnce/SetOptimizeDone = optimize; heavy logic lives in
      same-unit Bridge* free functions + cells, bridge methods only orchestrate. }
    procedure NewBound(const ASessionId: string);
    { T-23：有效 provider 族与当前模型（选择/清单/状态栏共用读面） }
    function EffectiveProviderFamily: string;
    function EffectiveSelectedModel: string;
    procedure LoadUiFoldCache;
    procedure LoadTreeFoldCache;
    procedure SetMirror;
    procedure ResolvePendingConfirm(AApproved: Boolean;
      const AFeedback: string);
    procedure RunTurnAsync(const AText: string);
    procedure FinishTurn;
    procedure RunOptimizeOnce(const AText: string);
    procedure SetOptimizeDone(const AOut: string; AOk: Boolean);
  public
    { K65 流式文本通道（turn 线程写 / UI tick 读；锁内）。
      仅 text_delta 入通道（thinking/tool 面留既有 UI）；版本++驱动重渲 }
    procedure AppendStreamDelta(const ADelta: TStreamDelta);
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    procedure ClearStreamText;
    { K71：整轮重试前挂起换装（不清屏）；下一流式 delta 到达时原子清旧 }
    procedure MarkStreamPendingWipe;
    { 刀 8: AProfileOverride 信任档位启动确认结果（''=不覆盖=config 提取值；
      经 constructor 传入 → 首帧 NewBound 即按确认后档位装配，不留窗口） }
    constructor Create(const AHome, ARoot: string; const ACfg: TObject = nil;
      const AProfileOverride: string = ''; const AModel: string = '';
      const AEffort: string = '');
    destructor Destroy; override;
    { S33：补全目录条目（只读单层；隐藏剔除；会话根内） }
    function ListDir(const ABase: string): TDirEntryArray;
    { FM-J：最近一次 ListDir 失败粘滞读数（见字段注）。 }
    function ListDirFailed: Boolean;
    { IRuntimePort }
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    { T-23：模型清单/切换（IRunPort 选择面；校验归模型单元，落 meta + 下发） }
    function ModelChoices(out AChoices: TStringArray; out ANote: string): Boolean;
    function SelectModel(const AModel, AEffort: string; AResetModel,
      AEffortGiven: Boolean; out ANote: string): Boolean;
    procedure Quit;
    { UI 循环轮询：版本推新 → 换出最新快照（True）并标已读 }
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    { S33b：优化结果轮询（UI 线程；有结果 → 换出并标已读） }
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    { B3a：confirm 问询轮询（UI 线程；True = worker 阻塞待应答） }
    function PollConfirm(out ATool, AReason: string): Boolean;
    { B3a：confirm 应答（UI 线程；唤醒 worker；无待决 no-op）。
      B69：拒绝可附理由经 AFeedback 回传（''=无理由） }
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    { F-F：always 批准应答（UI 线程；同批准 + Always 置位；
      拒绝/无待决恒 no-op，always 不沾拒绝路径）。 }
    procedure AnswerConfirmAlways;
    { B3a：confirm 阻塞问询（turn 线程经 BridgeConfirmProc；True = 已应答。
      F-F always 通道：AAlways=True = 用户显式 always（批准有效）。
      门测经本缝直驱问询路径，不得下沉 private） }
    function AskConfirm(const AToolName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    { S24 会话 picker 数据：当前根下最近会话（只读磁盘；锁内短操作） }
    function ListRecent: TSessionMetaArray;
    { K62 picker 两段式删除出口：绑定中会话与 busy 拒绝；
      磁盘删除经 code888.session.DeleteSession }
    function DeleteSessionById(const AId: string): Boolean;
    { K84/K85：picker 重命名出口——当前绑定会话经 runtime SetSessionTitle
      （非 busy 前提），其余磁盘 meta 改写；守卫链同 delete }
    function RenameSessionById(const AId, ANewTitle: string): Boolean;
    { K93：多根注册表装配（launch 启动时一次；构建期解析后只读）。
      未装配时 MoveSessionById fail-closed False }
    procedure SetProjectRoots(const AMgr: IGitManager; const ARoots: TStringArray);
    { K93：picker 跨根迁移出口——绑定中会话 v1 拒绝（append 句柄随目录
      迁移断持久化）、busy/空参拒绝、未装配注册表 fail-closed；
      其余走 code888.session.MoveSession 域操作（同项目守卫+原子重键） }
    function MoveSessionById(const ASrcId, ASrcKey, ADstRoot: string;
      AWithChanges: Boolean = False): TSessionMoveOutcome;
    { S41 折叠持久化：当前绑定会话的折叠 Id 集（取回；NewBound 读一次缓存） }
    function TakeFoldIds: TuiFoldIdArray;
    { S41 折叠持久化：差异写回当前绑定会话 ui.json（原子写；失败静默不崩） }
    function SaveUiFoldState(const AIds: array of string): Boolean;
    { S45b 左栏折叠态：工作区桶的折叠项目键集（取回；NewBound 读一次缓存，
      跨会话恒定故不随换绑重读） }
    function TakeTreeFoldKeys: TuiFoldIdArray;
    { S45b 左栏折叠态：规范 JSON 原子写 tree/<wsKey>/fold.json（失败静默） }
    function SaveTreeFoldJson(const AJson: string): Boolean;
    { M7×D19 刀 3：工作树恢复状态（状态条展示；nil 安全——'unavailable' 带 error） }
    function WorkspaceInfo: TTuiWorkspaceInfo;
    { P3-bptui：断点面二法（IRunPort 写一 + ISnapshotPort 读一；
      本地表 + 推送 FRuntime；忙态写拒、读放行；不抛；
      P2-47 加显式 enabled 入口；P2-61 删恒启用旧别名）。 }
    function BreakpointSetEnabled(const ATool, AInput: string;
      AEnabled: Boolean; out ANote: string): Boolean;
    function BreakpointClear(const AId: string;
      out ANote: string): Boolean;
    function BreakpointList(out ANote: string): Boolean;
    { P2-10 jobs slash 只读面（在表快照只读行文；FRuntime=nil 即
      'no background jobs'；忙态可读；不抛）。 }
    function JobsList(out ANote: string): Boolean;
    { P3-panel row5：cap 回执（本地窄口恒 False=不灰；
      daemon IdeCaps 另见 server CONTRACT §9.5；不抛）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵（TUI OnTick 每拍直驱：无前台 turn 时推进
      心跳 + 终态落轨一次；返回收割到的终态数；FRuntime=nil 即 0；
      FSession=nil 即只推心跳不落轨（Tick 侧语义）；收割>0 即同步
      刷新镜像（下拍 PollSnapshot 即见 job_finished）；不抛）。 }
    function JobsTick: Integer;
    { E2-T1 窄口三法（port.pas §E1.2 声明面已冻结，签名逐字对齐；桥只报
      事实，裁决留 TUI 侧 EditorOpenVerdictOf / ExternalEditDecide）：
      读面入 IWorkspacePort，写面/外部编辑面入 IRunPort（§31 写只经窄口）。 }
    function ReadFileText(const APath: string; ACap: Int64; out AText: string;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote: string): TuiFileReadStatus;
    function FileSave(const APath, AText: string; out ANote: string): Boolean;
    function ExternalEditRun(const APath, ASeedText: string; ACap: Int64;
      out ANewText: string; out AExitCode: Integer;
      out AStale, ANewOverCap, ANewBad: Boolean;
      out ANote: string): Boolean;
    { t14a 只读仓储面（IWorkspaceRead；复用 core git 只读，不触 workspace 写路径；不抛） }
    function RepoDiscover(const AStartPath: string): string;
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
    property IsBusy: Boolean read FBusy;
    property ErrorText: string read FError;
    { t14b：桥本地分类码 + 环形内存日志（UI 诊断可读；锁内读） }
    function LastErrorCode: TTuiBridgeErr;
    function ErrorLogCount: Integer;
    function ErrorLogAt(AIdx: Integer): string;
    { P1 Destroy 降级显式记因读口（''=正常 join，无超时放弃） }
    function DestroyNote: string;
    property QuitRequested: Boolean read FQuit;
    { 刀 21：会话根/home（OSC 8 链接检测的路径基准）}
    property SessionRoot: string read FRoot;
    property SessionHome: string read FHome;
    { IRuntimePort 属性 getter（接口映射） }
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
    { 非引用计数桥：loop 持有接口 + launch 手动 Free 共存，禁用自动释放 }
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

{ B80 迁移目标路径规整单点（K93 实现，见 implementation：
  trim → 绝对化 → 去尾分隔符；调用方空参前置守卫）。
  接口暴露仅供门测直驱契约，生产调用仍走 MoveSessionById。 }
function NormalizeMoveDstRoot(const APath: string): string;

{ t14b 桥错误面诊断串（纯函数；门测直驱契约）。 }
function TuiBridgeErrToStr(ACode: TTuiBridgeErr): string;
{ R720 开仓失败文案单源（DiffQuery 开仓抛错/空柄两腿各一处手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kPortOpenFailedPrefix = 'open failed: ';
function PortOpenFailedText(const ARepoPath: string): string;
const
  kPortEmptyRootText = 'empty work root';
function PortEmptyRootText: string;
const
  kPortDiscoverFailedText = 'discover failed';
function PortDiscoverFailedText: string;
const
  kPortNotGitPrefix = 'not a git repository: ';
function PortNotGitText(const AWorkRoot: string): string;
const
  kPortDiffFailedPrefix = 'diff failed: ';
function PortDiffFailedText(const AErr: string): string;
const
  kBridgeDestroyJoinTimeoutText = 'destroy_join_timeout_10s: turn worker did not exit in 10s, waited until exit';
function BridgeDestroyJoinTimeoutText: string;

{ 词法根内判定经 cells 本地单源（core.path 纯串；门测 parity 面）。 }
function TuiPathWithinRoot(const ARoot, APath: string): Boolean;

{ R25 原子写单源（§31 写只经窄口）：桥 FileSave 体与门测/探针真盘腿
  （tuitest.fakeport 真盘模式）同源直调，禁第二实现；语义见 implementation。
  接口暴露仅供门测/探针直驱，生产写路径仍走 IRunPort.FileSave。 }
function TuiFileSaveAtomic(const APath, AText: string;
  out ANote: string): Boolean;

implementation

uses
  { 体-only 依赖收敛于此（接口仅门面 + 端口）：
    TUI 仅经 runtime 命令/快照面 + session 门面装配（registry）；
    配置/装配/对比/优化一律经 runtime 门面，迁移经 session 门面，
    工作区派生/折叠/路径经 cells，体内不直连 provider/env/permission/foldpersist。 }
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.path,
  nextpas.core.git.base,
  nextpas.core.git.factory,
  nextpas.core.errors,
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.time,
  { E2-T1 三法体-only 依赖：读面 UTF-8 校验（text.utf8）+ 写面 string→bytes
    （bytes.ops 单源）+ 外部编辑（process 原语/env 读面）。接口面零新增。 }
  nextpas.core.bytes.ops,
  nextpas.core.os.env,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.text.utf8,
  code888.runtime.jobs,
  code888.tui.img,
  code888.version,
  code888.provider.model,
  code888.workspace.git;

{ N4：保留 inline 转发（调用面 tests/tui/test_loop TestTuiPathWithinRoot 锁定；
  体内仅一行委托 CellPathWithinRoot，禁展开第二实现；见 check-duplication 规则 7）。 }
function TuiPathWithinRoot(const ARoot, APath: string): Boolean; inline;
begin
  Result := CellPathWithinRoot(ARoot, APath);
end;

{ R720 开仓失败文案单源实现（与 kPortOpenFailedPrefix 同词；改词即两腿同红）。 }
function PortOpenFailedText(const ARepoPath: string): string;
begin
  Result := kPortOpenFailedPrefix + ARepoPath;
end;
function PortEmptyRootText: string;
begin
  Result := kPortEmptyRootText;
end;
function PortDiscoverFailedText: string;
begin
  Result := kPortDiscoverFailedText;
end;
function PortNotGitText(const AWorkRoot: string): string;
begin
  Result := kPortNotGitPrefix + AWorkRoot;
end;
function PortDiffFailedText(const AErr: string): string;
begin
  Result := kPortDiffFailedPrefix + AErr;
end;
function BridgeDestroyJoinTimeoutText: string;
begin
  Result := kBridgeDestroyJoinTimeoutText;
end;

{ t14b 错误面：分类码→稳定诊断串（UI 日志/断言可读；纯函数无异常）。 }
function TuiBridgeErrToStr(ACode: TTuiBridgeErr): string;
begin
  case ACode of
    tbeNone: Result := 'none';
    tbeTurnCore: Result := 'turn_core';
    tbeTurnUnknown: Result := 'turn_unknown';
    tbeFinishCore: Result := 'finish_core';
    tbeOptimizeNoRuntime: Result := 'optimize_no_runtime';
    tbeOptimizeFailed: Result := 'optimize_failed';
    tbeOptimizeException: Result := 'optimize_exception';
    tbeConfirmTimeout: Result := 'confirm_timeout';
    tbeDestroyJoinTimeout: Result := 'destroy_join_timeout';
  else
    Result := 'unknown';
  end;
end;

{ R25 写面单源（IRunPort.FileSave 窄口体；§31：写只经窄口，TUI 不旁路）：
  core fs.WriteAtomic（同目录临时 + fsync + rename）原子落盘；权限沿原文件
  Stat.Permission（新文件缺省 PermDefault）；失败即 False + ANote（调用方保
  buffer 与 dirty 态，不静默丢字）；全程不抛。R25 起本写入由 loop 的保存
  作业线程调用（nextpas.core.tui.task），无共享态 → 线程内自洽。 }
function TuiFileSaveAtomic(const APath, AText: string;
  out ANote: string): Boolean;
var
  LPerm: TFilePermission;
begin
  ANote := '';
  Result := False;
  if APath = '' then
  begin
    ANote := 'save failed: empty path';
    Exit;
  end;
  try
    LPerm := PermDefault;
    if Exists(APath) then
      LPerm := Stat(APath).Permission;
    WriteAtomic(APath, StringToBytes(AText), LPerm);
    Result := True;
  except
    on E: Exception do
    begin
      ANote := 'save failed: ' + E.Message;
      Result := False;
    end;
  end;
end;

{ t14b 错误面 free 缝：异常→本地分类码 + 诊断串（不抛；零新依赖）。
  EAbort/取消类向上归 unknown（调用方按拒绝/中断收尾，不误标失败码）。 }
function BridgeClassifyTurnErr(E: TObject; out ADetail: string): TTuiBridgeErr;
begin
  if E = nil then
  begin
    ADetail := '';
    Exit(tbeTurnUnknown);
  end;
  if E is nextpas.core.base.ECore then
  begin
    ADetail := nextpas.core.base.ECore(E).Message;
    Exit(tbeTurnCore);
  end;
  if E is nextpas.core.exception.Exception then
  begin
    ADetail := nextpas.core.exception.Exception(E).Message;
    Exit(tbeTurnUnknown);
  end;
  ADetail := E.ClassName;
  Result := tbeTurnUnknown;
end;

{ t14b 错误面 free 缝：桥锁内记错（分类码 + 文本 + 有界环形日志 32 条；
  调用方已持 FLock；只复用既有串引用，无逐 delta 分配）。 }
procedure BridgeNoteError(ABridge: TRuntimeBridge; ACode: TTuiBridgeErr;
  const ADetail: string);
const
  kCap = 32;
var
  LLine: string;
  LI: Integer;
begin
  ABridge.FErrCode := ACode;
  if ACode = tbeNone then
    ABridge.FError := ''
  else if ADetail = '' then
    ABridge.FError := '[' + TuiBridgeErrToStr(ACode) + ']'
  else
    ABridge.FError := '[' + TuiBridgeErrToStr(ACode) + '] ' + ADetail;
  if ACode = tbeNone then
    Exit;
  LLine := ABridge.FError;
  if ABridge.FErrCount < kCap then
  begin
    SetLength(ABridge.FErrLog, ABridge.FErrCount + 1);
    ABridge.FErrLog[ABridge.FErrCount] := LLine;
    Inc(ABridge.FErrCount);
  end
  else
  begin
    { 环形满：逐项前移（串托管引用须经赋值守引用计数，不可用 Move） }
    for LI := 0 to kCap - 2 do
      ABridge.FErrLog[LI] := ABridge.FErrLog[LI + 1];
    ABridge.FErrLog[kCap - 1] := LLine;
  end;
end;

{ S33：补全目录基解析经 cells（相对按会话根；绝对/逃逸回落根；零拷贝透传） }
function TuiResolveListDirBase(const ARoot, ABase: string): string;
begin
  Result := CellResolveListDirBase(ARoot, ABase);
end;

{ 池任务载荷：SubmitDirect 要求 AData 存活到任务完成 → 堆分配
  （server.daemon 的 TTurnArgs 同款模式） }
type
  PTurnArgs = ^TTurnArgs;
  TTurnArgs = record
    Bridge: TRuntimeBridge;
    Text: string;
  end;

  POptArgs = ^TOptArgs;
  TOptArgs = record
    Bridge: TRuntimeBridge;
    Text: string;
  end;

{ threadvar 桥引用：turn 任务线程内流回调取本桥（server.agent 同款模式） }
threadvar
  GBridge: TRuntimeBridge;

{ 流观察者回调（TRuntime 要求全局过程，不能是方法） }
procedure BridgeDelta(const ADelta: TStreamDelta);
begin
  { K65：text_delta 累积进桥流式通道（版本++驱动 UI tick 重渲→尾块渐进） }
  if GBridge <> nil then
    GBridge.AppendStreamDelta(ADelta);
end;

{ K71 整轮重试回调（turn 线程内）：不清屏——置挂起换装标志，新流首帧
  到达时原子清旧草稿再入新文（观感连续：冻结→无缝续写；对比「立即消失」
  无闪烁无惊扰）。最终失败仍走 FinishTurn 清尾 + Failed（诚实呈现）。
  半截内容绝不入库（session 只记成功 Fold 的消息），绝不重复上屏 }
procedure BridgeTurnRestart;
begin
  if GBridge <> nil then
    GBridge.MarkStreamPendingWipe;
end;

{ K83 重试瞬态提示推送（turn 线程内）：note 已写入 runtime，镜像整体
  刷新（GetState 投影带出）+ 版本++——重试窗口无 delta，快照版本不会
  自推，借此让 UI 下次 poll 即见（清除推 '' 同通路归零） }
procedure BridgeRetryNote(const ANote: string);
begin
  if GBridge <> nil then
    GBridge.SetMirror;
end;

{ B3a confirm 回调（TRuntime 要求全局过程，不能是方法；threadvar 取桥，
  与 BridgeDelta 同模式）。nil 桥 → fail-closed 未应答（调用方按拒绝收尾） }
function BridgeConfirmProc(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
  if GBridge <> nil then
    Result := GBridge.AskConfirm(AToolName, AReason, AApproved, AFeedback,
      AAlways);
end;

procedure TurnTaskProc(AData: Pointer);
var
  Args: PTurnArgs;
  Prev: TRuntimeBridge;
begin
  Args := PTurnArgs(AData);
  { threadvar 模式（同 server.agent GAgentNotifier）：turn 线程内回调取本桥 }
  Prev := GBridge;
  GBridge := Args^.Bridge;
  try
    Args^.Bridge.RunTurnAsync(Args^.Text);
  finally
    GBridge := Prev;
    Dispose(Args);
  end;
end;

{ S33b：优化任务（轻量 completion 一回合；不占 turn 状态） }
procedure OptimizeTaskProc(AData: Pointer);
var
  Args: POptArgs;
  Prev: TRuntimeBridge;
begin
  Args := POptArgs(AData);
  Prev := GBridge;
  GBridge := Args^.Bridge;
  try
    Args^.Bridge.RunOptimizeOnce(Args^.Text);
  finally
    GBridge := Prev;
    Dispose(Args);
  end;
end;

{ 并发守卫 seam（巨类瘦身：换绑/删除的 FBusy 锁样板收敛于此；
  与 RunRequest/MoveSessionById 内持锁临界区同语义——短锁只读/置位，
  不在锁内做 IO；零拷贝、无堆分配；异常路径锁必释放） }
function BridgeIsBusy(ABridge: TRuntimeBridge): Boolean;
begin
  ABridge.FLock.Acquire;
  try
    Result := ABridge.FBusy;
  finally
    ABridge.FLock.Release;
  end;
end;

function BridgeTryEnterBusy(ABridge: TRuntimeBridge): Boolean;
begin
  ABridge.FLock.Acquire;
  try
    if ABridge.FBusy then
      Exit(False);
    ABridge.FBusy := True;
    Result := True;
  finally
    ABridge.FLock.Release;
  end;
end;

procedure BridgeLeaveBusy(ABridge: TRuntimeBridge);
begin
  ABridge.FLock.Acquire;
  try
    ABridge.FBusy := False;
  finally
    ABridge.FLock.Release;
  end;
end;

{ ── 上帝类瘦身 seam：重逻辑下沉同单元自由函数，桥方法仅编排 + 委托 ── }

function BridgeAcquireBoundSession(const AHome, ARoot, ASessionId: string): TSession;
var
  LForeign: TSession;
begin
  LForeign := nil;
  if (ASessionId <> '') and
    not SessionExists(AHome, EncodeWorkspaceKey(ARoot), ASessionId) then
  begin
    try
      LForeign := LoadSessionById(AHome, ASessionId);
    except
      on E: ECore do
        LForeign := nil;
      on E: Exception do
        LForeign := nil;
    end;
  end;
  if LForeign <> nil then
    Exit(LForeign);
  Result := OpenOrCreateSession(AHome, ARoot, ASessionId);
end;

procedure BridgeRefreshBoundWorkspace(ABridge: TRuntimeBridge; const AProfileStr: string);
var
  LReqP, LReqM, LRecTxt, LReqTxt, LExecNote: string;
  LEffProv, LProvNote: string;
begin
  ABridge.FWork.State := '';
  ABridge.FWork.Active := '';
  WorkspaceRefresh(ABridge.FWork, ABridge.FSession.Root, ABridge.FSession.BoundWorktreeId);
  if ABridge.FSession.Root <> '' then
    ABridge.FRuntime.Assembly.SetLogicalRoot(ABridge.FSession.Root)
  else
    ABridge.FRuntime.Assembly.SetLogicalRoot(ABridge.FRoot);
  ABridge.FWork.ExecNote := '';
  if ABridge.FRuntime.Assembly.DescribeExecRequest(ABridge.FConfig, AProfileStr, LReqP, LReqM) then
  begin
    if not ABridge.FRuntime.Assembly.CompareExecContext(ABridge.FSession.SandboxProfile,
      ABridge.FSession.SandboxMode, LReqP, LReqM, LRecTxt, LReqTxt, LExecNote) then
      ABridge.FWork.ExecNote := LExecNote;
    ABridge.FSession.RecordExecContext(LReqP, LReqM);
  end;
  ABridge.FRuntime.Assembly.InstallConfiguredProvider;
  LEffProv := ABridge.FRuntime.Assembly.ConfiguredProviderName;
  if not ABridge.FRuntime.Assembly.CompareConfiguredProvider(ABridge.FSession.ProviderName, LProvNote) then
  begin
    if ABridge.FWork.ExecNote <> '' then
      ABridge.FWork.ExecNote := ABridge.FWork.ExecNote + '; ';
    ABridge.FWork.ExecNote := ABridge.FWork.ExecNote + LProvNote;
  end;
  ABridge.FSession.RecordProvider(LEffProv);
end;

{ G14 第二刀：BridgeLastUserText 已下沉 cells.CellLastUserText；
  本单元无残留实现，ContinueRun 直调 cells 单源（只搬家不改签名）。 }

function BridgeMoveWithChangesOutcome(const AHome: string; AReg: TProjectRegistry;
  AGit: IGitManager; const ASrcKey, ASrcId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;
begin
  Result := smoFailed;
  try
    Result := MoveSessionWithChanges(AHome, AReg, AGit, ASrcKey, ASrcId, ADstRoot, ASrcDir);
  except
    on E: ESessionOpFailed do
      Exit(smoFailed);
    on E: EGitError do
      Exit(smoFailed);
    on E: ECore do
      Exit(smoFailed);
    on E: Exception do
      Exit(smoFailed);
  end;
end;

{ t14a 只读仓储 free 缝（桥方法仅编排委托；per-call 本地 manager 无共享态无锁；
  经 workspace.git 门面 StatusDetailed/DiffWorkingTreeEx 只读面，
  不触 workspace 写路径与 runtime/provider；空参/异常全收敛，不抛；
  零拷贝证据=单次 SetLength + 逐 hunk Copy（O(hunks)，无逐 hunk 重配 O(n²)；
  Lines 引用拷贝 O(total)）） }
function BridgeDiscoverRepo(const AStartPath: string): string;
var
  Mgr: IGitManager;
begin
  Result := '';
  if AStartPath = '' then
    Exit;
  try
    Mgr := NewGitManager;
    if Mgr = nil then
      Exit;
    if not Mgr.Initialize then
      Exit;
    try
      Result := Mgr.DiscoverRepository(AStartPath);
    except
      on E: ECore do
        Result := '';
      on E: ENextPasError do
        Result := '';
      on E: EGitError do
        Result := '';
      on E: Exception do
        Result := '';
    end;
  except
    on E: ECore do
      Result := '';
    on E: ENextPasError do
      Result := '';
    on E: Exception do
      Result := '';
  end;
end;

function BridgeQueryDiff(const AWorkRoot, ARef: string;
  out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
var
  WRepo: IGitRepository;
  WD: code888.workspace.git.TGitDiff;
  LRef, LRepoPath: string;
  FI, HI, N, Total: Integer;
begin
  AHunks := nil;
  AError := '';
  Result := False;
  if AWorkRoot = '' then
  begin
    AError := PortEmptyRootText;
    Exit;
  end;
  LRef := ARef;
  if LRef = '' then
    LRef := 'HEAD';
  { T5：经 workspace.git 门面（发现 + Diff 只读面）；失败收敛为 AError，不抛 }
  try
    LRepoPath := GitDiscoverRepository(AWorkRoot);
  except
    on E: Exception do
    begin
      AError := PortDiscoverFailedText;
      Exit;
    end;
  end;
  if LRepoPath = '' then
  begin
    AError := PortNotGitText(AWorkRoot);
    Exit;
  end;
  try
    WRepo := OpenRepository(LRepoPath);
  except
    on E: Exception do
    begin
      AError := PortOpenFailedText(LRepoPath);
      Exit;
    end;
  end;
  if (WRepo = nil) or (not WRepo.IsOpen) then
  begin
    AError := PortOpenFailedText(LRepoPath);
    Exit;
  end;
  try
    WD := WRepo.Diff(LRef);
  except
    on E: Exception do
    begin
      AError := PortDiffFailedText(E.Message);
      Exit;
    end;
  end;
  Total := 0;
  for FI := 0 to Length(WD.Files) - 1 do
    for HI := 0 to Length(WD.Files[FI].Hunks) - 1 do
      if Length(WD.Files[FI].Hunks[HI].Lines) > 0 then
        Inc(Total);
  SetLength(AHunks, Total);
  N := 0;
  for FI := 0 to Length(WD.Files) - 1 do
    for HI := 0 to Length(WD.Files[FI].Hunks) - 1 do
    begin
      if Length(WD.Files[FI].Hunks[HI].Lines) = 0 then
        Continue;
      AHunks[N].FileOld := WD.Files[FI].OldPath;
      AHunks[N].FileNew := WD.Files[FI].NewPath;
      AHunks[N].OldStart := WD.Files[FI].Hunks[HI].OldStart;
      AHunks[N].OldCount := WD.Files[FI].Hunks[HI].OldCount;
      AHunks[N].NewStart := WD.Files[FI].Hunks[HI].NewStart;
      AHunks[N].NewCount := WD.Files[FI].Hunks[HI].NewCount;
      AHunks[N].Header := WD.Files[FI].Hunks[HI].Header;
      AHunks[N].Lines := Copy(WD.Files[FI].Hunks[HI].Lines, 0,
        Length(WD.Files[FI].Hunks[HI].Lines));
      Inc(N);
    end;
  AError := '';
  Result := True;
end;

{ P1 热路径/生命周期显式常量（单源；门测直驱语义）：
  kConfirmHardTimeoutMs=confirm 120s 硬超时 fail-closed（BridgeAwaitConfirm 显式记因）；
  kConfirmSliceInitMs/kConfirmSliceMaxMs=等待切片指数退避（10ms 起至 100ms 帽）；
  kDestroyJoinTimeoutNs=Destroy 10s join 上限（超时记因后继续阻塞等收束，不抛不弃 turn 落盘） }
const
  kConfirmHardTimeoutMs = 120000;
  kConfirmSliceInitMs = 10;
  kConfirmSliceMaxMs = 100;
  kDestroyJoinTimeoutNs = 10000000000;

function BridgeAwaitConfirm(ABridge: TRuntimeBridge; out AApproved: Boolean;
  out AFeedback: string; out AAlways: Boolean): Boolean;
var
  LSliceMs, LElapsedMs: Int64;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
  LSliceMs := kConfirmSliceInitMs;
  LElapsedMs := 0;
  while True do
  begin
    ABridge.FConfirmEvent.WaitTimeout(LSliceMs * 1000000);
    ABridge.FLock.Acquire;
    try
      if ABridge.FConfirm.Answered then
      begin
        ConfirmTakeAnswerAlways(ABridge.FConfirm, AApproved, AFeedback,
          AAlways);
        Result := True;
        Exit;
      end;
      if ABridge.FQuit then
      begin
        ConfirmResolve(ABridge.FConfirm, False, '');
        Exit(False);
      end;
    finally
      ABridge.FLock.Release;
    end;
    Inc(LElapsedMs, LSliceMs);
    if LElapsedMs >= kConfirmHardTimeoutMs then
    begin
      ABridge.ResolvePendingConfirm(False, '');
      ABridge.FLock.Acquire;
      try
        BridgeNoteError(ABridge, tbeConfirmTimeout, 'confirm_timeout_120s');
      finally
        ABridge.FLock.Release;
      end;
      Exit(False);
    end;
    if LSliceMs < kConfirmSliceMaxMs then
    begin
      LSliceMs := LSliceMs * 2;
      if LSliceMs > kConfirmSliceMaxMs then
        LSliceMs := kConfirmSliceMaxMs;
    end;
  end;
end;

constructor TRuntimeBridge.Create(const AHome, ARoot: string;
  const ACfg: TObject; const AProfileOverride: string;
  const AModel: string; const AEffort: string);
begin
  inherited Create;
  FHome := AHome;
  FRoot := ARoot;
  FConfig := ACfg;
  FProfileOverride := AProfileOverride;
  FInitialModel := AModel;
  FInitialEffort := AEffort;
  FLock := Mutex;
  FPool := ThreadPool(1);
  FConfirmEvent := Event(True);   { B3a：manual-reset（NewBound 前备好） }
  try
    NewBound('');
  except
    { 构造失败不留半初始化对象（NewBound 已回收会话/runtime）。 }
    Free;
    raise;
  end;
end;

destructor TRuntimeBridge.Destroy;
var
  LJoined: Boolean;
begin
  ResolvePendingConfirm(False, '');   { B3a：先放行阻塞的 confirm，池任务可收尾 }
  if FRuntime <> nil then
  begin
    FRuntime.RequestCancel;   { 打断在飞 turn，随后等任务收尾 }
    LJoined := False;
    try
      if FPool <> nil then
        LJoined := FPool.WaitAllTimeout(kDestroyJoinTimeoutNs);
    except
      on E: Exception do
        LJoined := False;
    end;
    if not LJoined then
    begin
      { P1 超时记因后继续阻塞等收束再释放：turn worker 仅协作式
        RequestCancel，未证已停前不得 Free FRuntime/FSession（否则
        UAF）亦不得提前清回调；此处 WaitAll 不抛，记因保留可观测 }
      if FLock <> nil then
      begin
        FLock.Acquire;
        try
          FDestroyNote :=
            BridgeDestroyJoinTimeoutText;
          BridgeNoteError(Self, tbeDestroyJoinTimeout, FDestroyNote);
        finally
          FLock.Release;
        end;
      end
      else
      begin
        FDestroyNote :=
          BridgeDestroyJoinTimeoutText;
      end;
      try
        if FPool <> nil then
          FPool.WaitAll;
      except
        on E: Exception do
          ;
      end;
    end;
    try
      FRuntime.Assembly.SetAssistantStreamCallback(nil);
    except
      on E: Exception do
        ;
    end;
    try
      FRuntime.Assembly.SetRetryNoteCallback(nil);
    except
      on E: Exception do
        ;
    end;
    FRuntime.Free;
    FRuntime := nil;
  end;
  try
    FSession.Free;
  except
    on E: Exception do
      ;
  end;
  FSession := nil;
  try
    FRegistry.Free;
  except
    on E: Exception do
      ;
  end;
  FRegistry := nil;
  inherited Destroy;
end;

{ ── bridge装配 seam（工作区/折叠经 cells，装配对比经 runtime 门面；不碰会话磁盘操作） ── }

{ 装配会话（新建或恢复） + runtime + 流观察者 + 初始镜像
  分层收敛：config/provider/执行上下文经 runtime 命令面注入，工作区/折叠
  只读派生经 cells，tui 不直连 L2 实现，仅经 session + runtime 完成装配；
  工作树派生交 cells.WorkspaceRefresh，provider 装配/对比交 runtime 门面，
  镜像刷新交 SetMirror（职责分离）；失败路径保留可用性，资源异常完整 }
procedure TRuntimeBridge.NewBound(const ASessionId: string);
var
  LProfileStr: string;
  LOldSession: TSession;
  LOldRuntime: TRuntime;
  LModel, LEffort, LFamily, LModelChecked, LErr: string;
  LRecModel, LRecEffort, LResetNote: string;
  LModelFromMeta, LEffortFromMeta, LResetModel, LResetEffort: Boolean;
begin
  LOldSession := FSession;
  LOldRuntime := FRuntime;
  FSession := nil;
  FRuntime := nil;
  ResolvePendingConfirm(False, '');   { B3a：换绑无在飞 turn，残留待决一律拒绝 }
  FWork.State := '';
  FWork.Active := '';
  FWork.Note := '';
  FWork.Error := '';
  try
    FSession := BridgeAcquireBoundSession(FHome, FRoot, ASessionId);
    FRuntime := TRuntime.Create;
    try
      FRuntime.BindSession(FSession, False);
      FRuntime.Assembly.ConfigureAssembly(FConfig, FProfileOverride, LProfileStr);
      { T-23：有效选择（CLI > 会话 meta > 配置）先校验再落 meta。
        配置层坏值同样 fail-fast（带可用清单），不静默下发；仅 CLI 显式
        项回写 meta，配置保持最低优先级、不因一次启动变成会话选择。
        族以「本次实际装配的 provider」为准——会话记录代表上次运行，
        配置漂移时装配层按当前配置建链（B193 warn-and-adopt），故校验
        必须对齐装配族；旧族留下的选择在新族下不成立时清 meta 回落，
        CLI 显式值仍 fail-fast（不阻绑、不跨族下发）。 }
      LFamily := FRuntime.Assembly.ConfiguredProviderName;
      LModelFromMeta := (FInitialModel = '') and (FSession.ModelName <> '');
      LEffortFromMeta := (FInitialEffort = '') and (FSession.Effort <> '');
      LModel := FInitialModel;
      if LModel = '' then
        LModel := FSession.ModelName;
      if LModel = '' then
        LModel := FRuntime.Assembly.EffectiveModelName;
      LEffort := FInitialEffort;
      if LEffort = '' then
        LEffort := FSession.Effort;
      if LEffort = '' then
        LEffort := FRuntime.Assembly.EffectiveEffort;
      LModelChecked := '';
      LResetModel := False;
      LResetEffort := False;
      LResetNote := '';
      if LModel <> '' then
        if not code888.provider.model.ValidateModelForProvider(LFamily,
          LModel, LModelChecked, LErr) then
        begin
          if not LModelFromMeta then
            raise EInvalidArgument.Create('model: ' + LErr);
          LResetModel := True;
          LResetNote := 'model reset (provider=' + LFamily + ')';
          LModel := '';
          LModelChecked := '';
        end;
      if not code888.provider.model.ValidateEffort(LEffort, LErr) then
      begin
        if not LEffortFromMeta then
          raise EInvalidArgument.Create('effort: ' + LErr);
        LResetEffort := True;
        if LResetNote <> '' then
          LResetNote := LResetNote + '; ';
        LResetNote := LResetNote + 'effort reset';
        LEffort := '';
      end;
      if (FInitialModel <> '') or (FInitialEffort <> '') or LResetModel or
        LResetEffort then
      begin
        if FInitialModel <> '' then
          LRecModel := LModelChecked
        else if LResetModel then
          LRecModel := ''
        else
          LRecModel := FSession.ModelName;
        if FInitialEffort <> '' then
          LRecEffort := code888.provider.model.NormalizeEffort(LEffort)
        else if LResetEffort then
          LRecEffort := ''
        else
          LRecEffort := FSession.Effort;
        FSession.RecordModelSelection(LRecModel, LRecEffort);
      end;
    except
      FRuntime.Free;
      FRuntime := nil;
      FSession.Free;
      FSession := nil;
      raise;
    end;
  except
    on E: Exception do
    begin
      if LOldRuntime <> nil then
      begin
        LOldRuntime.Assembly.SetAssistantStreamCallback(nil);
        LOldRuntime.Assembly.SetRetryNoteCallback(nil);
      end;
      if FSession = nil then
        FSession := LOldSession
      else
        LOldSession.Free;
      if FRuntime = nil then
        FRuntime := LOldRuntime
      else
        LOldRuntime.Free;
      raise;
    end;
  end;
  if LOldRuntime <> nil then
  begin
    LOldRuntime.Assembly.SetAssistantStreamCallback(nil);
    LOldRuntime.Assembly.SetRetryNoteCallback(nil);
    LOldRuntime.Free;
  end;
  if (LOldSession <> nil) and (LOldSession <> FSession) then
    LOldSession.Free;
  { 会话恢复/装配与只读派生分离：仓库身份经 cells.WorkspaceRefresh
  （core fs 探测，不触 workspace/git 域） }
  BridgeRefreshBoundWorkspace(Self, LProfileStr);
  { 旧族选择被清：与 provider 漂移 note 同一条状态条通路告知（不静默）。 }
  if LResetNote <> '' then
  begin
    if FWork.ExecNote <> '' then
      FWork.ExecNote := FWork.ExecNote + '; ';
    FWork.ExecNote := FWork.ExecNote + LResetNote;
  end;
  { B193: 生效 provider 记录 + 漂移告知（B188 CLI 面同族；TUI 无显式旗标，
    取 warn-and-adopt（执行上下文 note 同形），不拒绑；未记录恒一致） }
  FRuntime.Assembly.SetAssistantStreamCallback(@BridgeDelta);
  FRuntime.Assembly.SetTurnRestartCallback(@BridgeTurnRestart);
  FRuntime.Assembly.SetRetryNoteCallback(@BridgeRetryNote);
  FRuntime.Assembly.SetConfirmCallback(@BridgeConfirmProc);   { B3a：doom-loop/工具确认进模态 }
  SetMirror;
  LoadUiFoldCache;
  LoadTreeFoldCache;
end;

{ M7×D19 刀 3+4：工作树恢复状态——UI 状态条展示面（UI 线程读，NewBound 同线程写，
  无竞争）。成功 → WorktreeStateToStr(bound_main/bound_worktree) + active/note；
  失败 → 'unavailable' + error。Note 拼接工作树 note/error + 执行上下文漂移 note
  （后者独立保存，工作树失败不吞上下文告知） }
function TRuntimeBridge.WorkspaceInfo: TTuiWorkspaceInfo;
begin
  Result := WorkspaceViewToInfo(FWork);
end;

{ t14a 只读仓储面（无锁无共享态；重逻辑在 Bridge* free 缝，桥方法仅委托；
  窄口注入可测：会话经 IWorkspaceRead 消费本桥；无 workspace 写路径） }
function TRuntimeBridge.RepoDiscover(const AStartPath: string): string;
begin
  Result := BridgeDiscoverRepo(AStartPath);
end;

function TRuntimeBridge.DiffQuery(const AWorkRoot, ARef: string;
  out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
begin
  Result := BridgeQueryDiff(AWorkRoot, ARef, AHunks, AError);
end;

{ S41：读当前绑定会话 ui.json → FFold 缓存经 cells（不存在/坏文件/超帽 → 空；fail-soft）。 }
procedure TRuntimeBridge.LoadUiFoldCache;
begin
  if FSession = nil then
  begin
    FoldClear(FFold);
    Exit;
  end;
  FoldCacheLoad(FFold, FHome, EncodeWorkspaceKey(FRoot), FSession.Id);
end;

{ S45b：读左栏折叠态 tree/<wsKey>/fold.json → FTreeFold 缓存经 cells
  （不存在/坏文件/超帽 → 空；fail-soft）。桶是工作区键而非会话 Id：
  左树跨会话，折叠是它的视图偏好。 }
procedure TRuntimeBridge.LoadTreeFoldCache;
begin
  TreeFoldCacheLoad(FTreeFold, FHome, EncodeWorkspaceKey(FRoot));
end;

{ P1 镜像刷新：全量快照只走 turn 边界/装配/状态兜底（NewBound/FinishTurn/
  RequestStatus/RetryNote）；GetState 锁外取（只持 session 锁，不嵌桥锁），
  锁内仅引用换出 + 原子发布（短临界防撕裂；零拷贝 COW 引用） }
procedure TRuntimeBridge.SetMirror;
var
  LSnap: TSessionSnapshot;
begin
  if FRuntime = nil then
    Exit;
  LSnap := FRuntime.GetState;
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    SnapshotStore(FMirror, LSnap);
  finally
    FLock.Release;
  end;
end;

{ P1/K65/K66 增量 delta：热路径每 delta 只做流分段追加（存引用零拷贝，
  容量倍增均摊O(1)）+ Snap.State 轻量跟进（GetState.State 快照串，
  与旧 AgentStateToStr 同值；经 Assembly/Queue 收敛后旧 AgentState 别名不再使用）+
  SnapshotTouch bump（无 Messages 全量拷贝、无锁内 GetState）。
  终态/预算/消息折叠仍经 FinishTurn 全量 SetMirror 边界对齐 }
procedure TRuntimeBridge.AppendStreamDelta(const ADelta: TStreamDelta);
var
  LState: string;
begin
  LState := '';
  if FRuntime <> nil then
  begin
    try
      LState := FRuntime.GetState.State;
    except
      on E: Exception do
        LState := '';
    end;
  end;
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    StreamTailAppend(FStream, ADelta);
    if LState <> '' then
      FMirror.Snap.State := LState;
    SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.PollStreamTail(out AThink,
  AText: string): TStreamPhase;
begin
  FLock.Acquire;
  try
    StreamTailRead(FStream, AThink, AText, Result);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.ClearStreamText;
begin
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    if StreamTailClearDirty(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.MarkStreamPendingWipe;
begin
  { K71：只置标志不清屏——旧草稿冻结在屏（观感连续），新流首帧原子换装 }
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    if StreamTailMarkWipe(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RunTurnAsync(const AText: string);
var
  Refs: TTuiImageRefs;
  Msg: TMessage;
  LText, LUri, LDetail: string;
  I, LKept: Integer;

begin
  try
    { 刀 57：占位符 → 读文件 → data URI 图文消息（锚 grok
      build_content_blocks——附件成功才带 image block、失败剥占位符；
      wire 文本保留成功占位符 = LLM 可读引用标记） }
    Refs := TuiExtractImagePlaceholders(AText);
    if Length(Refs) > 0 then
    begin
      LText := AText;
      Msg := Default(TMessage);
      Msg.Role := mrUser;
      SetLength(Msg.Parts, 1);
      LKept := 0;
      for I := 0 to Length(Refs) - 1 do
        if TuiLoadImageRefUri(Refs[I].Path, LUri) then
        begin
          Inc(LKept);
          SetLength(Msg.Parts, LKept + 1);
          Msg.Parts[LKept] := MakeImagePart(LUri);
        end
        else
          LText := TuiStripPlaceholder(LText, Refs[I].Placeholder);
      Msg.Parts[0] := MakeTextPart(LText);
      { 全部附件失败且文本空 → 无有效内容不发起 }
      if (LKept = 0) and (Trim(LText) = '') then
      begin
        FinishTurn;
        Exit;
      end;
      FRuntime.RunTurnMessage(Msg);
    end
    else
      FRuntime.RunTurnText(AText);
  except
    on E: ECore do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, BridgeClassifyTurnErr(E, LDetail), LDetail);
      finally
        FLock.Release;
      end;
    end;
    on E: Exception do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, BridgeClassifyTurnErr(E, LDetail), LDetail);
      finally
        FLock.Release;
      end;
    end;
  end;
  try
    FinishTurn;
  except
    on E: ECore do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, tbeFinishCore, nextpas.core.base.ECore(E).Message);
      finally
        FLock.Release;
      end;
    end;
    on E: ENextPasError do
    begin
      FLock.Acquire;
      try
        BridgeNoteError(Self, tbeFinishCore, nextpas.core.exception.ENextPasError(E).Message);
      finally
        FLock.Release;
      end;
    end;
  end;
end;

procedure TRuntimeBridge.FinishTurn;
begin
  ClearStreamText;   { K65：流式尾清空与终态快照同点——同 tick 内定稿消息取代尾块 }
  SetMirror;   { 终态快照（Idle / Failed）供 UI 状态条 }
  FLock.Acquire;
  try
    FBusy := False;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RunRequest(const AText: string);
var
  W: PTurnArgs;
begin
  if AText = '' then
    Exit;
  FLock.Acquire;
  try
    if FBusy then
      Exit;                     { turn 进行中：忽略重入 }
    FBusy := True;
    BridgeNoteError(Self, tbeNone, '');   { 新 turn 清诊断面（日志保留） }
    { K65：新 turn 从空通道开始（防上轮残留）；已持锁，内联 helper }
    { 锁内联清双通道（不可调 ClearStreamText——重入锁 EDEADLK，K65 教训） }
    if StreamTailClearDirty(FStream) then
      SnapshotTouch(FMirror);
  finally
    FLock.Release;              { 锁内不做事，先放开再发起 }
  end;
  { 会话已在 Create 装配；turn 直接跑 }
  New(W);
  W^.Bridge := Self;
  W^.Text := AText;
  FPool.SubmitDirect(W, @TurnTaskProc);
end;

procedure TRuntimeBridge.CancelRun;
begin
  ResolvePendingConfirm(False, '');   { B3a：先放行阻塞的 confirm（按拒绝收尾） }
  if FRuntime <> nil then
    FRuntime.RequestCancel;
end;

procedure TRuntimeBridge.ResumeSession(const AId: string);
begin
  if AId = '' then
    Exit;
  { 换绑期间视作忙，防 RunRequest 抢占旧 FRuntime（与 NewSession 同 seam） }
  if not BridgeTryEnterBusy(Self) then
    Exit;
  try
    NewBound(AId);
  finally
    BridgeLeaveBusy(Self);
  end;
end;

{ S36：/new——新建会话（空 id = 全新会话；语义同 ResumeSession：
  turn 中不换；换绑后镜像刷新 → UI 空会话 + 新 id） }
procedure TRuntimeBridge.NewSession;
begin
  if not BridgeTryEnterBusy(Self) then
    Exit;
  try
    NewBound('');
  finally
    BridgeLeaveBusy(Self);
  end;
end;

{ S37：/continue——重发最后一条用户文本（新 turn）；无消息静默 }
procedure TRuntimeBridge.ContinueRun;
var
  LText: string;
begin
  if FSession = nil then
    Exit;
  LText := CellLastUserText(FSession);
  if LText <> '' then
    RunRequest(LText);
end;

{ S33b：/optimize——提交流程：锁内检查空闲 → 池任务 → 线程内单回合
  completion → SetOptimizeDone 回注（版本队列）。不占 FBusy（turn 锁），
  与 turn 并行（fake 立即返回；真实 provider 各走各的连接）。 }
procedure TRuntimeBridge.OptimizePrompt(const AText: string);
var
  P: POptArgs;
begin
  if AText = '' then
    Exit;
  FLock.Acquire;
  try
    if not OptBegin(FOpt) then
      Exit;                     { 上次优化未回：忽略重入 }
  finally
    FLock.Release;
  end;
  New(P);
  P^.Bridge := Self;
  P^.Text := AText;
  FPool.SubmitDirect(P, @OptimizeTaskProc);
end;

procedure TRuntimeBridge.RunOptimizeOnce(const AText: string);
var
  LOk: Boolean;
  LTrace, LDetail: string;
  LCode: TTuiBridgeErr;
begin
  { t14b 优化失败可诊断：分类码 + 诊断串落内存日志（UI 经 LastErrorCode/
    ErrorLog* 读），不再吞异常；桥不抛（fail-soft 收口仍在桥内）。 }
  LOk := False;
  LTrace := '';
  LDetail := '';
  LCode := tbeNone;
  if FRuntime = nil then
  begin
    SetOptimizeDone('', False);
    FLock.Acquire;
    try
      BridgeNoteError(Self, tbeOptimizeNoRuntime, 'no runtime bound');
    finally
      FLock.Release;
    end;
    Exit;
  end;
  try
    LOk := FRuntime.Assembly.OptimizePromptOnce(AText, LTrace);
    if not LOk then
    begin
      LTrace := '';
      LCode := tbeOptimizeFailed;
      LDetail := 'provider completion empty';
    end;
  except
    on E: ECore do
    begin
      LTrace := '';
      LOk := False;
      LCode := tbeOptimizeException;
      LDetail := nextpas.core.base.ECore(E).Message;
    end;
    on E: Exception do
    begin
      LTrace := '';
      LOk := False;
      LCode := tbeOptimizeException;
      LDetail := E.ClassName + ': ' + nextpas.core.exception.Exception(E).Message;
    end;
  end;
  if LCode <> tbeNone then
  begin
    FLock.Acquire;
    try
      BridgeNoteError(Self, LCode, LDetail);
    finally
      FLock.Release;
    end;
  end;
  SetOptimizeDone(LTrace, LOk);
end;

procedure TRuntimeBridge.SetOptimizeDone(const AOut: string; AOk: Boolean);
begin
  FLock.Acquire;
  try
    OptDone(FOpt, AOut, AOk);
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.PollOptimizeResult(out AText: string;
  out AOk: Boolean): Boolean;
begin
  Result := False;
  FLock.Acquire;
  try
    Result := OptPoll(FOpt, AText, AOk);
  finally
    FLock.Release;
  end;
end;

{ t14b 错误面读口（UI 诊断；锁内短拷贝，无 IO 不抛）。 }
function TRuntimeBridge.LastErrorCode: TTuiBridgeErr;
begin
  FLock.Acquire;
  try
    Result := FErrCode;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.ErrorLogCount: Integer;
begin
  FLock.Acquire;
  try
    Result := FErrCount;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.ErrorLogAt(AIdx: Integer): string;
begin
  Result := '';
  FLock.Acquire;
  try
    if (AIdx >= 0) and (AIdx < FErrCount) and
      (AIdx < Length(FErrLog)) then
      Result := FErrLog[AIdx];
  finally
    FLock.Release;
  end;
end;
{ P1 Destroy 降级显式记因读口（锁内短拷贝，无 IO 不抛；''=正常 join） }
function TRuntimeBridge.DestroyNote: string;
begin
  Result := '';
  if FLock = nil then
  begin
    Result := FDestroyNote;
    Exit;
  end;
  FLock.Acquire;
  try
    Result := FDestroyNote;
  finally
    FLock.Release;
  end;
end;
{ B3a：解决待决 confirm（应答/取消/退出/销毁/换绑共用；无待决 no-op） }
procedure TRuntimeBridge.ResolvePendingConfirm(AApproved: Boolean;
  const AFeedback: string);
var
  Had: Boolean;
begin
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    Had := ConfirmResolve(FConfirm, AApproved, AFeedback);
    if Had and (FConfirmEvent <> nil) then
      FConfirmEvent.SetEvent;
  finally
    FLock.Release;
  end;
end;

{ B3a：confirm 阻塞问询（turn 线程）。True = 主循环已应答；
  False = fail-closed 未应答（重入/未装配/退出/超时；调用方按拒绝收尾）。
  等待时不持 FLock（主循环应答需拿锁）；manual-reset 事件只由解决路径置位。
  有界等待显式化：WaitTimeout 切片（kConfirmSliceInitMs 起指数退避至
  kConfirmSliceMaxMs 帽）+ kConfirmHardTimeoutMs 120s 硬超时 fail-closed
  并记因 tbeConfirmTimeout（BridgeAwaitConfirm）；每片复查 Answered/Quit
  （防 Reset/解决竞态丢唤醒，Quit 先行即使事件未置位亦放行）；无堆分配、
  零拷贝（栈上标量 + 锁守卫复用）。
  二元取舍：codex 三档 approve/edit/deny、grok 全键盘三键超出既有
  TConfirmCallback 二元契约，取 y/n 二元（opencode 二元同构）；
  F-F always 由模态键经 AnswerConfirmAlways（见下）置位，不动二元主路。 }
function TRuntimeBridge.AskConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
  FLock.Acquire;
  try
    if (FConfirmEvent = nil) or not ConfirmBegin(FConfirm, AToolName, AReason) then
      Exit;
    FConfirmEvent.Reset;
    if FQuit then
    begin
      ConfirmResolve(FConfirm, False, '');
      if FConfirmEvent <> nil then
        FConfirmEvent.SetEvent;
      Exit(False);
    end;
  finally
    FLock.Release;
  end;
  Result := BridgeAwaitConfirm(Self, AApproved, AFeedback, AAlways);
end;

function TRuntimeBridge.PollConfirm(out ATool, AReason: string): Boolean;
begin
  FLock.Acquire;
  try
    ConfirmPollCopy(FConfirm, ATool, AReason, Result);
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.AnswerConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  { B69：feedback 仅拒绝有语义——批准恒清空，调用方误传不穿透 }
  if AApproved then
    ResolvePendingConfirm(True, '')
  else
    ResolvePendingConfirm(False, AFeedback);
end;

procedure TRuntimeBridge.AnswerConfirmAlways;
var
  Had: Boolean;
begin
  { F-F：批准 + always 置位（B69 批准清空 feedback 规则保持；
    无待决 no-op）。 }
  if FLock = nil then
    Exit;
  FLock.Acquire;
  try
    Had := ConfirmResolve(FConfirm, True, '', True);
    if Had and (FConfirmEvent <> nil) then
      FConfirmEvent.SetEvent;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RequestStatus;
begin
  SetMirror;                  { 兜底刷新；turn 中镜像已持续更新 }
end;

function TRuntimeBridge.EffectiveProviderFamily: string;
begin
  { 族 = 实际装配的 provider（配置/env）；会话记录只作旧档兜底，
    两者在正常绑定时一致（BridgeRefreshBoundWorkspace 记录生效族）。 }
  Result := '';
  if FRuntime <> nil then
    Result := FRuntime.Assembly.ConfiguredProviderName;
  if (Result = '') and (FSession <> nil) then
    Result := FSession.ProviderName;
end;

function TRuntimeBridge.EffectiveSelectedModel: string;
begin
  if FRuntime <> nil then
    Result := FRuntime.Assembly.EffectiveModelName
  else if FSession <> nil then
    Result := FSession.ModelName
  else
    Result := '';
end;

function TRuntimeBridge.ModelChoices(out AChoices: TStringArray;
  out ANote: string): Boolean;
begin
  AChoices := nil;
  ANote := '';
  if FSession = nil then
  begin
    ANote := 'no session';
    Exit(False);
  end;
  AChoices := code888.provider.model.ModelChoices(EffectiveProviderFamily,
    EffectiveSelectedModel);
  if FRuntime <> nil then
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, FRuntime.Assembly.EffectiveEffort)
  else
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, FSession.Effort);
  Result := True;
end;

function TRuntimeBridge.SelectModel(const AModel, AEffort: string;
  AResetModel, AEffortGiven: Boolean; out ANote: string): Boolean;
var
  LModel, LEffort, LErr: string;
  LKeepModel, LKeepEffort: Boolean;
begin
  Result := False;
  ANote := '';
  if FSession = nil then
  begin
    ANote := 'no session';
    Exit;
  end;
  LKeepModel := (not AResetModel) and (AModel = '');
  LKeepEffort := not AEffortGiven;
  if AResetModel then
    LModel := ''
  else if AModel <> '' then
  begin
    if not code888.provider.model.ValidateModelForProvider(
      EffectiveProviderFamily, AModel, LModel, LErr) then
    begin
      ANote := LErr;
      Exit;
    end;
  end
  else
    { 只改 effort：模型选择面保持现状。 }
    LModel := '';
  LEffort := code888.provider.model.NormalizeEffort(AEffort);
  if not LKeepEffort then
    if not code888.provider.model.ValidateEffort(LEffort, LErr) then
    begin
      ANote := LErr;
      Exit;
    end;
  if LKeepEffort then
    LEffort := '';
  if FRuntime <> nil then
    FRuntime.Assembly.SelectModel(LModel, LEffort, LKeepModel, LKeepEffort);
  if LKeepEffort then
  begin
    if FRuntime <> nil then
      LEffort := FRuntime.Assembly.EffectiveEffort
    else
      LEffort := FSession.Effort;
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, LEffort);
  end
  else
    ANote := code888.provider.model.ModelSelectionText(EffectiveProviderFamily,
      EffectiveSelectedModel, LEffort);
  { 状态栏/镜像即刻可见（选择不是下一轮才生效的隐藏状态）。 }
  SetMirror;
  Result := True;
end;

procedure TRuntimeBridge.Quit;
begin
  ResolvePendingConfirm(False, '');   { B3a：退出先放行阻塞的 confirm }
  FLock.Acquire;
  try
    FQuit := True;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.GetSessionRoot: string;
begin
  Result := FRoot;
end;

function TRuntimeBridge.GetSessionHome: string;
begin
  Result := FHome;
end;

function TRuntimeBridge.GetQuitRequested: Boolean;
begin
  FLock.Acquire;
  try
    Result := FQuit;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TRuntimeBridge._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TRuntimeBridge.PollSnapshot(out Snap: TSessionSnapshot): Boolean;
begin
  Result := False;
  if FLock = nil then
    Exit;
  { P1 读写分离：无推新时无锁快返（原子 Version vs Seen），不持锁不阻塞 turn；
    有推新才持短锁换出并标已读 }
  if not SnapshotHasUpdate(FMirror) then
    Exit(False);
  FLock.Acquire;
  try
    Result := SnapshotPoll(FMirror, Snap);
  finally
    FLock.Release;
  end;
end;

{ ── 会话操作 seam（只经 session 门面：最近/删除/改名/迁移/折叠/目录；
  磁盘语义由 code888.session 定义，桥内仅守卫链 + 委托，不自建持久化） ── }
function TRuntimeBridge.ListRecent: TSessionMetaArray;
begin
  { picker 数据 = 只读磁盘快照；多根聚合投影交 cells（注册表只读借用）。 }
  Result := CollectRecentMetas(FHome, EncodeWorkspaceKey(FRoot), FRegistry);
end;

function TRuntimeBridge.DeleteSessionById(const AId: string): Boolean;
begin
  { K62：守卫链——空 Id / 绑定中会话 / turn 中一律拒绝；
    其余走磁盘删除（meta+events+ui 清理语义由 code888.session 定义） }
  Result := False;
  if AId = '' then
    Exit;
  if (FRuntime <> nil) and (AId = FRuntime.Assembly.SessionId) then
    Exit;
  if BridgeIsBusy(Self) then
    Exit;
  Result := DeleteSession(FHome, EncodeWorkspaceKey(FRoot), AId);
end;

function TRuntimeBridge.RenameSessionById(const AId, ANewTitle: string): Boolean;
begin
  { K84/K85/K87：守卫链（空 Id/空题）+ 双路分流——当前绑定会话经
    runtime SetSessionTitle 出口；K87 起 busy 中放行（TSession 内锁
    串行化 meta 变更面，turn 线程每事件 SaveMeta 与改名互斥，末写者
    全量快照不回退新题），其余走磁盘 meta 改写（刀 84） }
  Result := False;
  if (AId = '') or (ANewTitle = '') then
    Exit;
  if (FRuntime <> nil) and (AId = FRuntime.Assembly.SessionId) then
  begin
    FRuntime.Assembly.SetSessionTitle(ANewTitle);
    Exit(True);
  end;
  Result := RenameSession(FHome, EncodeWorkspaceKey(FRoot), AId, ANewTitle);
end;

{ K93：迁移目标路径规整经 cells 单点（trim→绝对化→去尾分隔符；门测直驱契约）。 }
function NormalizeMoveDstRoot(const APath: string): string;
begin
  Result := CellNormalizeMoveDstRoot(APath);
end;

{ K93：多根注册表装配——launch 启动时一次；TProjectRegistry 构建期完成
  解析+去重、构建后只读，替换语义允许测试重装 }
procedure TRuntimeBridge.SetProjectRoots(const AMgr: IGitManager;
  const ARoots: TStringArray);
begin
  FGitMgr := AMgr;   { K99：随迁编排复用同一管理器 }
  FRegistry.Free;
  FRegistry := nil;
  FRegistry := TProjectRegistry.Create(AMgr, ARoots);
end;

function TRuntimeBridge.MoveSessionById(const ASrcId, ASrcKey,
  ADstRoot: string; AWithChanges: Boolean): TSessionMoveOutcome;
var
  S: TSession;
  LSrcDir: string;
begin
  { 守卫链：空参 / 未装配注册表 fail-closed / 绑定中 v1 拒绝（append 句柄
    随目录迁移断持久化）/ turn 中拒绝（非绑定会话无在飞 turn，此守卫为
    纵深防御，与 DeleteSessionById 同构）；其余走域操作 }
  Result := smoFailed;
  if (ASrcId = '') or (ASrcKey = '') or (ADstRoot = '') then
    Exit;
  if FRegistry = nil then
    Exit;
  if (FRuntime <> nil) and (ASrcId = FRuntime.Assembly.SessionId) then
    Exit;
  FLock.Acquire;
  try
    if FBusy then
      Exit;
    if AWithChanges then
    begin
      if FGitMgr = nil then
        Exit(smoFailed); { 显式随迁要求 Git 面，缺失则 fail-closed，不静默降级 }
      try
        S := LoadSessionById(FHome, ASrcId);
      except
        on E: ECore do
          Exit(smoFailed);
        on E: Exception do
          Exit(smoFailed);
      end;
      if S = nil then
        Exit(smoFailed);
      try
        LSrcDir := S.Root;
      finally
        S.Free;
      end;
      if LSrcDir = '' then
        Exit(smoFailed);
      Result := BridgeMoveWithChangesOutcome(FHome, FRegistry, FGitMgr,
        ASrcKey, ASrcId, NormalizeMoveDstRoot(ADstRoot), LSrcDir);
      Exit;
    end;
    if MoveSession(FHome, FRegistry, ASrcKey, ASrcId,
      NormalizeMoveDstRoot(ADstRoot)) then
      Result := smoMoved
    else
      Result := smoFailed;
  finally
    FLock.Release;
  end;
end;

{ S41 折叠持久化取回：当前绑定会话的折叠 Id 集（NewBound 读一次缓存；
  UI 线程直读，无需锁；返回拷贝防外部改写缓存） }
function TRuntimeBridge.TakeFoldIds: TuiFoldIdArray;
begin
  Result := FoldTakeCopy(FFold);
end;

{ S41 折叠持久化写回经 cells（原子写；失败静默不崩；幂等重试；
  补刀 M1：返回落盘成败，调用方失败不推进指纹）。 }
function TRuntimeBridge.SaveUiFoldState(const AIds: array of string): Boolean;
begin
  Result := True;
  if FSession = nil then
    Exit;
  Result := FoldCacheSave(FFold, FHome, EncodeWorkspaceKey(FRoot), FSession.Id, AIds);
end;

{ S45b 左栏折叠态取回：工作区桶的折叠项目键集（NewBound 读一次缓存；
  UI 线程直读无需锁；返回拷贝防外部改写缓存） }
function TRuntimeBridge.TakeTreeFoldKeys: TuiFoldIdArray;
begin
  Result := FoldTakeCopy(FTreeFold);
end;

{ S45b 左栏折叠态写回经 cells（原子写；失败静默不崩；幂等重试；
  补刀 M1：返回落盘成败）。 }
function TRuntimeBridge.SaveTreeFoldJson(const AJson: string): Boolean;
begin
  Result := TreeFoldCacheSave(FTreeFold, FHome, EncodeWorkspaceKey(FRoot), AJson);
end;

{ S33：补全目录条目（只读单层；隐藏剔除；≤500；基 = 会话根内；单源 CODE888_TUI_RUNTIMEPORT_MAX_ENTRIES） }
function TRuntimeBridge.ListDir(const ABase: string): TDirEntryArray;
const
  kMaxEntries = CODE888_TUI_RUNTIMEPORT_MAX_ENTRIES;
var
  LAll: TDirEntryArray;
  LI, LN: Integer;
  LPath: string;
begin
  Result := Default(TDirEntryArray);
  FListDirFailed := False;
  LPath := TuiResolveListDirBase(FRoot, ABase);
  { S39+：目录不存在/无权限 → 空候选（fail-soft）——此前 ENotFoundError
    从补全路径穿透到主循环直接崩 TUI（真机：composer 文本后按 '/' 形成
    "cx/" 路径 token → opendir cx/ 抛未捕获异常）；
    FM-J：失败同时置 ListDirFailed 粘滞（文件窗整页失败占位用；
    补全侧仍视空，与旧行为一致）。 }
  try
    LAll := FsReadDir(LPath);
  except
    on E: ECore do
    begin
      FListDirFailed := True;
      Exit;  { S39 fail-soft：任何 FsReadDir 异常均为空候选，不穿透主循环 }
    end;
    on E: ENextPasError do
    begin
      FListDirFailed := True;
      Exit;  { 同上（新 core 异常根；c/ 不存在即此分支） }
    end;
  end;
  LN := 0;
  for LI := 0 to Length(LAll) - 1 do
  begin
    { FM-J：空名损坏行透传（补全两侧跳过，文件窗失败行展示——
      此处不丢，判据下沉消费侧）。 }
    if LAll[LI].Name = '' then
    begin
      if LN >= kMaxEntries then
        Break;
      SetLength(Result, LN + 1);
      Result[LN].Name := '';
      Result[LN].IsDir := False;
      Inc(LN);
      Continue;
    end;
    if LAll[LI].Name[1] = '.' then
      Continue;                 { 隐藏文件/目录剔除 }
    if LN >= kMaxEntries then
      Break;
    SetLength(Result, LN + 1);
    Result[LN].Name := LAll[LI].Name;
    Result[LN].IsDir := LAll[LI].IsDir;
    Inc(LN);
  end;
end;

function TRuntimeBridge.ListDirFailed: Boolean;
begin
  Result := FListDirFailed;
end;

{ P3-bptui：本地断点管理三法（server HandleBreakpoint* 同语义本地版：
  key 本地组装（P2-20：input 非空即 `tool:input` exact，空即
  `BreakpointNameKeyOf` 名键，与 server P2-18 `BreakpointServerKeyOf`
  同形；TUI→server 跨层直引禁，语义由 runtime 叶单源保证）；同 Id
  覆盖不增行；新 Id 64 封顶 shed；忙态写拒（turn 在飞，
  server BreakpointBusy 同形）；清幂等；列表只读放行。写成功即快照
  推送 FRuntime（server 快照重装同形）；
  无 FRuntime（未装配）仍写表成功但不推送——NewBound 后快照带表重装。
  不抛；ANote 即用户可见回执行文）。
  P2-61 删恒启用旧别名（旧语义由 BreakpointSetEnabled(...,True) 承载）。 }
{ P2-47 显式 enabled 入口实现（与 CLI `--disabled`/daemon 同语义：
  本地表 Enabled 直写 + 快照推送；同 Id 覆盖不增行；封顶/忙态/空参
  fail-closed）。 }
function TRuntimeBridge.BreakpointSetEnabled(const ATool, AInput: string;
  AEnabled: Boolean; out ANote: string): Boolean;
var
  LKey, LId: string;
begin
  ANote := '';
  Result := False;
  { P2-20：空 input 即名键（server P2-18 同形）；空 tool 仍用法错。 }
  if (ATool = '') or (FSession = nil) then
  begin
    ANote := code888.tui.port.TuiBpNoteUsageToolRequired;
    Exit;
  end;
  if BridgeIsBusy(Self) then
  begin
    ANote := code888.tui.port.TuiBpNoteTableBusy;
    Exit;
  end;
  LKey := code888.protocol.MakeApprovalKey(ATool, AInput);
  if AInput = '' then
    LKey := code888.runtime.breakpoint.BreakpointNameKeyOf(ATool);
  { 本地 Id：tool 即 Id（picker 候选 tool 唯一面；同 tool 覆盖不增行，
    server 以显式 id 键，TUI 以 tool 键——两表面互不共享）。 }
  LId := ATool;
  if not code888.runtime.breakpoint.BreakpointSet(FBp, LId, LKey, AEnabled) then
  begin
    ANote := code888.tui.port.TuiBpNoteUsageToolRequired;
    Exit;
  end;
  if Length(FBp.Entries) > 64 then
  begin
    code888.runtime.breakpoint.BreakpointClear(FBp, LId);
    ANote := code888.tui.port.TuiBpNoteTableShed;
    Exit;
  end;
  if FRuntime <> nil then
    FRuntime.SetBreakpoints(
      code888.runtime.breakpoint.BreakpointSnapshot(FBp));
  ANote := code888.tui.port.TuiBpNoteSetPrefix + LId;
  Result := True;
end;

function TRuntimeBridge.BreakpointClear(const AId: string;
  out ANote: string): Boolean;
var
  LHad: Boolean;
begin
  { 幂等：空参/缺席仍 True（server BreakpointScopeClearPure 同形）。 }
  if AId = '' then
  begin
    ANote := code888.tui.port.TuiBpNoteAbsent;
    Exit(True);
  end;
  if FSession = nil then
  begin
    ANote := code888.tui.port.TuiBpNoteAbsent;
    Exit(True);
  end;
  if BridgeIsBusy(Self) then
  begin
    ANote := code888.tui.port.TuiBpNoteTableBusy;
    Exit(False);
  end;
  { P2-69 单扫描：在席判据即叶 Clear 返回（空参前置已拒，见上；
    预扫循环与叶内扫描同值，删预扫——行为零变，见真桥 clear 腿）。 }
  LHad := code888.runtime.breakpoint.BreakpointClear(FBp, AId);
  if FRuntime <> nil then
    FRuntime.SetBreakpoints(
      code888.runtime.breakpoint.BreakpointSnapshot(FBp));
  if LHad then
    ANote := code888.tui.port.TuiBpNoteClearedPrefix + AId
  else
    ANote := code888.tui.port.TuiBpNoteAbsent;
  Result := True;
end;

function TRuntimeBridge.BreakpointList(out ANote: string): Boolean;
begin
  { 只读放行（忙态可查；server HandleBreakpointList 同形）。 }
  ANote := code888.runtime.breakpoint.BreakpointListNote(FBp);
  Result := True;
end;

{ P2-10 jobs slash 只读面实现（见类注）：FRuntime.Jobs.Snapshots
  单锁值拷贝 → 行数组 → 行文单源 `TuiJobsRowsNote`
  （`id state beat` 逗点拼接，recorded 不上行文——回执是人读摘要，
  脚本走 CLI 四列；与 daemon 跟随读同文）；
  FRuntime=nil 即空表同文；全程不抛。
  P2-14 收敛：先前手工拼串已并入单源（P2-13 `TuiJobsNoteOf`
  同一单源），同文由 `test_loop jobs bridge single source` 钉住。 }
function TRuntimeBridge.JobsList(out ANote: string): Boolean;
var
  JL: TJobSnapshotArray;
  J: Integer;
  LRows: code888.tui.port.TUiJobRowArray;
begin
  Result := True;
  try
    if FRuntime <> nil then
      JL := FRuntime.Jobs.Snapshots
    else
      JL := nil;
    SetLength(LRows, Length(JL));
    for J := 0 to High(JL) do
    begin
      LRows[J].Id := JL[J].Id;
      LRows[J].State := JobStateToStr(JL[J].State);
      LRows[J].Beat := JL[J].Beat;
    end;
    ANote := code888.tui.port.TuiJobsRowsNote(LRows);
  except
    on E: Exception do
      ANote := code888.runtime.jobs.JobsEmptyNoteText;
  end;
end;

function TRuntimeBridge.BreakpointCapped(out ACapped: Boolean): Boolean;
begin
  { 本地窄口恒不灰（桥直连本地 runtime；daemon cap 回执面另见
    server CONTRACT §9.5，TUI 本地泵不直取引擎面）。 }
  ACapped := False;
  Result := True;
end;

{ P2-6 jobs 宿主节拍泵实现（见类注）：FRuntime.Jobs.Tick 薄转发；
  时间戳与 runtime.NowTs 同源（nextpas.core.time 门面）；
  收割>0 即 SetMirror（镜像刷新与落轨同 tick，下拍即见）；
  全程不抛（UI tick 永不因后台泵崩）。 }
function TRuntimeBridge.JobsTick: Integer;
var
  LNow: string;
begin
  Result := 0;
  if FRuntime = nil then
    Exit;
  try
    LNow := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
    Result := FRuntime.Jobs.Tick(FSession, LNow);
    if Result > 0 then
      SetMirror;
  except
    on E: Exception do
      Result := 0;
  end;
end;

{ E2-T1 读面（IWorkspacePort 窄口追加，签名照 port.pas §E1.2）：桥只报事实
  （状态 + 探测位 + 诊断 note），裁决在 feature 域 EditorOpenVerdictOf。
  顺序 = 缺失/目录 → size → 读入：超帽只回实测 size、不进内存；读段经
  core fs.TryReadFileText（内含尺寸复检）；任何异常形状收敛 tfrIoError；
  全程不抛。 }
function TRuntimeBridge.ReadFileText(const APath: string; ACap: Int64;
  out AText: string; out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
  out ANote: string): TuiFileReadStatus;
var
  LInfo: TFileInfo;
begin
  { 五 out 先取安全缺省（空文本视作无 NUL 的合法 UTF-8）：任何早退分支都留
    可判读的回包形状。 }
  AText := '';
  AByteLen := 0;
  AHasNul := False;
  AValidUtf8 := True;
  ANote := '';
  Result := tfrIoError;
  try
    if (APath = '') or (not Exists(APath)) or (not IsFile(APath)) then
    begin
      { 目录与缺失同拒（不读盘）；符号链接经 Stat 跟随由 IsFile 归类。 }
      ANote := 'not found: ' + APath;
      Exit(tfrNotFound);
    end;
    LInfo := Stat(APath);
    AByteLen := LInfo.Size;
    if LInfo.Size > ACap then
    begin
      { 超帽不读入内存（AByteLen 回实测 size；负帽走同臂）。 }
      ANote := 'size ' + IntToStr(LInfo.Size) + ' over cap ' + IntToStr(ACap);
      Exit(tfrTooLarge);
    end;
    if not TryReadFileText(APath, AText, SizeUInt(ACap)) then
    begin
      { 读失败仍回 Stat 实测字节数（观测值不丢）。 }
      AText := '';
      ANote := 'read failed: ' + APath;
      Exit(tfrIoError);
    end;
    AByteLen := Length(AText);
    AHasNul := System.Pos(#0, AText) > 0;
    AValidUtf8 := UTF8ValidString(AText);
    Result := tfrOk;
  except
    on E: Exception do
    begin
      AText := '';
      ANote := 'read error: ' + E.Message;
      Result := tfrIoError;
    end;
  end;
end;

{ E2-T1 写面（IRunPort 窄口追加；§31：写只经窄口）：体 = TuiFileSaveAtomic
  单源（R25：由 loop 保存作业线程调用，见该函数注释）。 }
function TRuntimeBridge.FileSave(const APath, AText: string;
  out ANote: string): Boolean;
begin
  Result := TuiFileSaveAtomic(APath, AText, ANote);
end;

{ E2-T1：编辑器命令分词（空白/制表分隔 + 双引号分组，引号不进 argv，
  逐字节对齐 core process.SplitCommandLine 语义）。core 该函数只存在于
  process.pas 实现段（未导出），桥内留最小同形实现；待 core 导出后回退
  单源（反哺队列 E2-T1-1，见报告）。 }
function BridgeSplitCommandLine(const S: string): TStringArray;
var
  I, J, Start, N: Integer;
  LInQ: Boolean;
begin
  Result := nil;
  SetLength(Result, 0);
  N := 0;
  I := 1;
  while I <= Length(S) do
  begin
    while (I <= Length(S)) and (S[I] in [' ', #9]) do
      Inc(I);
    if I > Length(S) then
      Break;
    Start := I;
    LInQ := False;
    while I <= Length(S) do
    begin
      if S[I] = '"' then
        LInQ := not LInQ
      else if (not LInQ) and (S[I] in [' ', #9]) then
        Break;
      Inc(I);
    end;
    Inc(N);
    SetLength(Result, N);
    Result[N - 1] := '';
    for J := Start to I - 1 do
      if S[J] <> '"' then
        Result[N - 1] := Result[N - 1] + S[J];
  end;
end;

{ E2-T1 外部编辑器回退（IRunPort 窄口追加；机械面，裁决在 TUI 侧
  ExternalEditDecide）：编辑器命令 $VISUAL > $EDITOR > 'vi'
  （BridgeSplitCommandLine 解析 argv，TryLookPath 解析可执行）；临时副本 0600
  （内容 = ASeedText，原文件不动，与目标同目录便于编辑器就地解析）；
  运行经 core process Command(...).Status（stdio 三流继承 = 交互式编辑器
  直连终端 + 真实退出码）；结束后只做机械探测（退出码 / 原文件 stale
  (size+mtime) / 新文超帽 / 新文含 NUL 或非 UTF-8），不做裁决；无论成败
  都删临时件；只有「无编辑器 / 种子建不出」才 False，编辑器跑了（哪怕
  非零退出）即 True；全程不抛。 }
function TRuntimeBridge.ExternalEditRun(const APath, ASeedText: string;
  ACap: Int64; out ANewText: string; out AExitCode: Integer;
  out AStale, ANewOverCap, ANewBad: Boolean; out ANote: string): Boolean;
const
  { 临时副本权限 0600：core fs 权限位是八进制字面量的十六进制书写
    （PermDefault = $1A4 = 0644），故 0600 = $180（= 6 shl 6 = 384）。 }
  kSeedPerm = TFilePermission($180);
var
  LEditor, LExe, LDir, LPattern, LTempPath: string;
  LArgv, LArgs: TStringArray;
  LBefore, LAfter: TFileInfo;
  LSeed: TBytes;
  LTempFile: IFile;
  LOut: TProcessOutput;
  LHad, LNow: Boolean;
  LSize, LWritten: Int64;
  LChunk: SizeUInt;
  LI: Integer;
begin
  { 安全缺省（AExitCode = -1 = 未跑）：早退分支也留可判读回包。 }
  ANewText := '';
  AExitCode := -1;
  AStale := False;
  ANewOverCap := False;
  ANewBad := False;
  ANote := '';
  Result := False;
  LTempPath := '';
  LHad := False;
  LBefore := Default(TFileInfo);
  try
    try
      { (1) 编辑器命令：空值视同未设（$VISUAL="" 不吞 $EDITOR）。 }
      if (not TryGetEnv('VISUAL', LEditor)) or (LEditor = '') then
        if (not TryGetEnv('EDITOR', LEditor)) or (LEditor = '') then
          LEditor := 'vi';
      LArgv := BridgeSplitCommandLine(LEditor);
      if Length(LArgv) = 0 then
      begin
        ANote := 'external edit: no editor';
        Exit;
      end;
      if not TryLookPath(LArgv[0], LExe) then
      begin
        ANote := 'external edit: editor not found: ' + LArgv[0];
        Exit;
      end;

      { (2) 原文件前像（stale 判据 = 在席性 + size + mtime；缺席即缺席态）。 }
      LHad := Exists(APath);
      if LHad then
        LBefore := Stat(APath);

      { (3) 临时副本 0600：TempFile 同目录 O_EXCL 取唯一名（它按 PermDefault
          建，故先 chmod 收紧再写内容——种子落盘前已是 0600）；原文件零触碰。 }
      LDir := FsPathDir(APath);
      if LDir = '' then
        LDir := GetTempDir;
      LPattern := '.code888-edit-' + FsPathBase(APath) + '.';
      LTempFile := TempFile(LDir, LPattern);
      LTempPath := LTempFile.Name;
      Chmod(LTempPath, kSeedPerm);
      LSeed := StringToBytes(ASeedText);
      LWritten := 0;
      while LWritten < Int64(Length(LSeed)) do
      begin
        LChunk := LTempFile.Write(LSeed[Integer(LWritten)],
          SizeUInt(Length(LSeed)) - SizeUInt(LWritten));
        if LChunk = 0 then
        begin
          ANote := 'external edit: seed write failed';
          Exit;
        end;
        Inc(LWritten, Int64(LChunk));
      end;
      LTempFile.Sync;
      LTempFile.Close;
      LTempFile := nil;

      { (4) 运行：argv = 编辑器自带参数 + 临时件路径。stdio 三流显式 stInherit
          （core 默认即继承）：交互式编辑器直连终端，挂起/恢复归调用方；
          Status 只等退出不抓输出 → 拿真实退出码（psExited=退出码 /
          psSignaled=信号号，均为可判事实）。 }
      SetLength(LArgs, Length(LArgv));
      for LI := 1 to Length(LArgv) - 1 do
        LArgs[LI - 1] := LArgv[LI];
      LArgs[Length(LArgv) - 1] := LTempPath;
      LOut := Command(LExe).Args(LArgs).Stdin(stInherit).Stdout(stInherit)
        .Stderr(stInherit).Status;
      AExitCode := LOut.ExitCode;
      ANote := 'external edit: editor exit ' + IntToStr(AExitCode);
      { 编辑器跑了即「可执行」（非零退出属裁决素材，不是执行失败）。 }
      Result := True;

      { (5) 机械探测（不做裁决）。 }
      LNow := Exists(APath);
      if LHad <> LNow then
        AStale := True
      else if LNow then
      begin
        LAfter := Stat(APath);
        AStale := (LAfter.Size <> LBefore.Size) or
          (LAfter.ModTime <> LBefore.ModTime);
      end;
      if not Exists(LTempPath) then
        ANote := ANote + '; temp copy gone'
      else
      begin
        LSize := FileSize(LTempPath);
        if LSize > ACap then
        begin
          { 超帽不读入内存：ANewText 置空 + 旗标置位（裁决侧只认旗标）。 }
          ANewOverCap := True;
          ANote := ANote + '; new text over cap';
        end
        else if TryReadFileText(LTempPath, ANewText, SizeUInt(ACap)) then
          ANewBad := (System.Pos(#0, ANewText) > 0) or
            (not UTF8ValidString(ANewText))
        else
          ANote := ANote + '; temp read failed';
      end;
    except
      on E: Exception do
      begin
        { 失败形状收敛（不抛）：编辑器已跑则保 True（探测缺口只入 note）。 }
        if Result then
          ANote := ANote + '; probe: ' + E.Message
        else
          ANote := 'external edit: ' + E.Message;
      end;
    end;
  finally
    { 无论成败都删临时件（原文件从未改名/删除）。 }
    if LTempPath <> '' then
      DeleteFile(LTempPath);
  end;
end;

end.