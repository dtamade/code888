unit code888.tui.runtimeport;

{**
 * M13 S23 — TRuntimeBridge：IRuntimePort 真实现。
 *
 * UI 主循环与池任务线程通过「快照镜像」交换数据（docs/tui/EVENTLOOP.md §3-4）：
 *   - turn 线程：每收到流式 delta → SetMirror（锁内换快照引用 + 版本 +1）
 *   - UI 线程：PollSnapshot（版本推新 → 换出快照 → TuiSession.SetSnapshot）
 *   - Cancel：RequestCancel（原子置态 + 打断 token；磁盘事件 turn 线程落）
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
  code888.provider,
  code888.runtime,
  code888.config,
  code888.tui.port;

type
  { M7×D19 刀 3：工作树恢复状态（UI 状态条展示面；bridge 每次装配后更新）
    快照面类型由端口统一导出，桥实现复用端口定义保证 IRuntimePort 一致 }
  TTuiWorkspaceInfo = code888.tui.port.TTuiWorkspaceInfo;
  TStreamPhase = code888.tui.port.TStreamPhase;

  { 运行时桥：IRuntimePort 真实现 + UI 侧轮询入口 }
  TRuntimeBridge = class(TInterfacedObject, IRuntimePort)
  private
    FHome: string;
    FRoot: string;
    FSession: TSession;
    FRuntime: TRuntime;
    { M7×D19 刀 3：工作树恢复状态（runtime 快照面经 session 派生；TUI 不直连 workspace 域） }
    FWorkspaceState: string;
    FWorkspaceActive: string;
    FWorkspaceNote: string;
    FWorkspaceError: string;
    { M7×D19 刀 4：执行上下文漂移 note（独立于工作树 note/error——
      工作树失败路径不得吞掉上下文告知） }
    FExecContextNote: string;
    { M13 装配一致性:cli 移交的 config(不 owns;LaunchTui 末尾释放;
      NewBound 每轮 ApplyConfig + 默认上下文工厂读白名单键) }
    FConfig: TConfig;
    { M7×D19 刀 8: 信任档位确认后的生效档位覆盖（''=不覆盖；
      constructor 传入——workspace/full-access 拒绝确认 → 降级 read-only，
      首帧 NewBound 即按确认结果装配） }
    FProfileOverride: string;
    FLock: INativeMutex;
    FMirror: TSessionSnapshot;
    FVersion: Int64;
    FSeenVersion: Int64;
    { K65/K66 流式尾通道：turn 线程 BridgeDelta 按 kind 分流累积（thinking/
      text）/ UI tick PollStreamTail 读；turn 提交清残留、FinishTurn 清空
      （与终态快照同点，无闪断窗口） }
    FStreamThink: string;
    FStreamText: string;
    FStreamPhase: TStreamPhase;   { K67：最后到达的 delta 类别 }
    { K71：整轮重试挂起换装——True 时下一流式 delta 先清双通道再入新文
      （观感连续：冻结→无缝续写；不立即清屏防闪烁） }
    FStreamPendingWipe: Boolean;
    FBusy: Boolean;
    FError: string;
    FQuit: Boolean;
    FPool: IThreadPool;
    { S33b：优化轻量通道（不占 turn；独立防重入 + 结果版本队列） }
    FProvider: TLLMProvider;
    FOptBusy: Boolean;
    FOptResult: string;
    FOptOk: Boolean;
    FOptVersion: Int64;
    FOptSeenVersion: Int64;
    { S41 折叠持久化：当前绑定会话的折叠 Id 缓存（NewBound 读一次 +
      保存后同步；loop 经 TakeFoldIds 拉取、经 SaveUiFoldState 写回） }
    FUiFoldIds: TuiFoldIdArray;
    { B3a confirm 通道（doom-loop/工具确认）：turn 线程阻塞事件 + 待决问询
      （主循环 PollConfirm 开模态应答；应答/取消/退出/销毁/换绑任一解决） }
    FConfirmEvent: IEvent;
    FConfirmPending: Boolean;
    FConfirmAnswered: Boolean;
    FConfirmApproved: Boolean;
    FConfirmFeedback: string;
    FConfirmTool: string;
    FConfirmReason: string;
    { K93：多根项目注册表（launch 装配一次；构建后只读=无锁安全；
      nil=未装配 → move fail-closed False） }
    FRegistry: TProjectRegistry;
    FGitMgr: IGitManager;   { K99：变更随迁三段式的 git 面（SetProjectRoots 装配） }
    procedure NewBound(const ASessionId: string);
    { 装配 seam：env→provider 唯一触点（实现直连 provider.assemble 收敛于此，
      其余装配/镜像代码不触 env/注册表细节）；workspace.git 发现唯一触点见
      RefreshWorkspaceView（状态条只读，不触写路径/restore/裁决） }
    function AssembleBridgeProvider: TLLMProvider;
    { 会话恢复/装配与镜像分离：NewBound 只做会话+runtime 装配编排，
      工作树只读派生收敛于此（唯一触达 IsGitRepoPath/workspace.git） }
    procedure RefreshWorkspaceView;
    procedure LoadUiFoldCache;
    procedure SetMirror;
    { B3a：解决待决 confirm（应答/取消/退出/销毁/换绑共用；无待决 no-op） }
    procedure ResolvePendingConfirm(AApproved: Boolean;
      const AFeedback: string);
    procedure RunTurnAsync(const AText: string);    procedure FinishTurn;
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
    constructor Create(const AHome, ARoot: string; const ACfg: TConfig = nil;
      const AProfileOverride: string = '');
    destructor Destroy; override;
    { S33：补全目录条目（只读单层；隐藏剔除；会话根内） }
    function ListDir(const ABase: string): TDirEntryArray;
    { IRuntimePort }
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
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
    { B3a：confirm 阻塞问询（turn 线程经 BridgeConfirmProc；True = 已应答。
      门测经本缝直驱问询路径，不得下沉 private） }
    function AskConfirm(const AToolName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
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
    procedure SaveUiFoldState(const AIds: array of string);
    { M7×D19 刀 3：工作树恢复状态（状态条展示；nil 安全——'unavailable' 带 error） }
    function WorkspaceInfo: TTuiWorkspaceInfo;
    property IsBusy: Boolean read FBusy;
    property ErrorText: string read FError;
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

{ B106 词法根内判定内联副本（见 implementation：permission 原语的装配点
  内联，TUI 不直连 permission 裁决域）。
  接口暴露仅供门测直驱 parity 契约（与 PathStartsWithRoot 同语义：退化根
  fail-closed；改原语必须同步改副本，反之亦然）。 }
function TuiPathWithinRoot(const ARoot, APath: string): Boolean;

implementation

uses
  { 体-only 实现依赖收敛于此（端口隔离 seam）：
    会话/迁移一律经 code888.session 门面（TSessionMoveOutcome 值标识符 +
    MoveSession/MoveSessionWithChanges 编排均经门面透传，不直连
    session.migration 子域）；provider.assemble 唯一触点
    AssembleBridgeProvider（env→provider，不直连 fake 注册细节）；
    workspace.git 唯一触点 RefreshWorkspaceView 经 IsGitRepoPath
    （状态条只读发现，不直连写路径/restore/permission 裁决）；
    tui.img 占位符纯函数（不直连 complete 补全实现）。
    nextpas.core.* 实现面（fs/path/git/errors/encoding/exception/text）
    均为体-only，已由 interface 下沉至此。
    例外：code888.session.migration 必须直连——Pascal 枚举值标识符
    不经类型别名透传（门面仅透传类型与函数），去 uses 即 12 处未定义。 }
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.path,
  nextpas.core.git,
  nextpas.core.errors,
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.text.conv,
  code888.session.migration,
  code888.provider.assemble,
  code888.workspace.git,
  code888.tui.foldpersist,
  code888.tui.img,
  code888.version;

{ 仓库身份判定经 workspace/git 薄包装（本单元不直连 core.git 做发现；
  唯一触达 workspace.git，调用点限定 RefreshWorkspaceView 只读派生） }
function IsGitRepoPath(const APath: string): Boolean; inline;
begin
  Result := code888.workspace.git.GitIsRepository(APath);
end;

{ 词法根内判定（permission.PathStartsWithRoot 纯谓词的装配点内联：
  TUI 不直连 permission 裁决域；输入已归一，仅前缀比对，无 IO 无异常。
  B106：与原语同语义（退化根 fail-closed：空根仅空对空，'/' 根仅自等）；
  改原语必须同步改此处 parity 测试，反之亦然。） }
function TuiPathWithinRoot(const ARoot, APath: string): Boolean; inline;
var
  R, P: string;
begin
  R := ExcludeTrailingPathDelimiter(PathToSlash(ARoot));
  P := PathToSlash(APath);
  if R = '' then
    Exit(P = '');
  if R = '/' then
    Exit(P = '/');
  Result := (P = R) or (Pos(R + '/', P) = 1);
end;

{ S33：补全目录基解析——相对路径基于会话根；绝对路径与 '..' 逃逸均回落根 }
function TuiResolveListDirBase(const ARoot, ABase: string): string;
var
  NormRoot, NormCand: string;
begin
  if ABase = '' then
    Exit(ARoot);
  if (ABase = './') or (ABase = '.') then
    Exit(ARoot);
  if PathIsAbsolute(ABase) then
  begin
    NormCand := PathToSlash(PathNormalize(ABase));
    NormRoot := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(ARoot)));
    if (NormRoot <> '') and TuiPathWithinRoot(NormRoot, NormCand) then
      Exit(ABase);
    Exit(ARoot);
  end;
  NormCand := PathToSlash(PathNormalize(PathJoinN([ARoot, ABase])));
  NormRoot := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(ARoot)));
  if (NormRoot <> '') and TuiPathWithinRoot(NormRoot, NormCand) then
    Exit(NormCand);
  Result := ARoot; { 逃逸或非法基回落根 }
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
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  Result := False;
  if GBridge <> nil then
    Result := GBridge.AskConfirm(AToolName, AReason, AApproved, AFeedback);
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

constructor TRuntimeBridge.Create(const AHome, ARoot: string;
  const ACfg: TConfig; const AProfileOverride: string);
begin
  inherited Create;
  FHome := AHome;
  FRoot := ARoot;
  FConfig := ACfg;
  FProfileOverride := AProfileOverride;
  FLock := Mutex;
  FPool := ThreadPool(1);
  FConfirmEvent := Event(True);   { B3a：manual-reset（NewBound 前备好） }
  NewBound('');
end;

destructor TRuntimeBridge.Destroy;
begin
  ResolvePendingConfirm(False, '');   { B3a：先放行阻塞的 confirm，池任务可收尾 }
  if FRuntime <> nil then
  begin
    FRuntime.RequestCancel;   { 打断在飞 turn，随后等任务收尾 }
    FPool.WaitAllTimeout(10000000000);   { 10s 上限；fake 立即返回 }
    FRuntime.SetAssistantStreamCallback(nil);
    FRuntime.SetRetryNoteCallback(nil);
    FRuntime.Free;
  end;
  FSession.Free;
  FRegistry.Free;
  inherited Destroy;
end;

{ 装配 seam：env→provider 唯一触点（本单元直连 provider.assemble 收敛于此；
  调用方 NewBound 只收 TLLMProvider 接口，不读 env/注册表；异常由调用方按
  装配失败路径处理，此处不吞错；无堆外资源，零拷贝返回接口引用） }
function TRuntimeBridge.AssembleBridgeProvider: TLLMProvider;
begin
  Result := ResolveConfiguredProvider;
end;

{ 工作树只读派生 seam：workspace.git 唯一触点（经 IsGitRepoPath 薄包装，
  不直连 core.git；只读 FSession.Root/BoundWorktreeId → FWorkspace*；
  失败一律 unavailable+error（fail-closed，可用性保留）；无 IO 抛穿透，
  ECore/ENextPasError/Exception 全收敛；零拷贝字段赋值，无快照拷贝） }
procedure TRuntimeBridge.RefreshWorkspaceView;
begin
  FWorkspaceNote := '';
  FWorkspaceError := '';
  if FSession.Root = '' then
  begin
    FWorkspaceState := 'unavailable';
    FWorkspaceActive := '';
    FWorkspaceError := 'no logical root';
    Exit;
  end;
  try
    if FSession.BoundWorktreeId <> '' then
    begin
      FWorkspaceState := 'bound_worktree';
      FWorkspaceActive := FSession.BoundWorktreeId;
      if not IsGitRepoPath(FSession.Root) then
      begin
        FWorkspaceState := 'unavailable';
        FWorkspaceActive := '';
        FWorkspaceError := 'not a git repository: ' + FSession.Root;
      end;
    end
    else
    begin
      if IsGitRepoPath(FSession.Root) then
      begin
        FWorkspaceState := 'bound_main';
        FWorkspaceActive := '';
      end
      else
      begin
        FWorkspaceState := 'unavailable';
        FWorkspaceError := 'not a git repository: ' + FSession.Root;
      end;
    end;
  except
    on E: ECore do
    begin
      FWorkspaceState := 'unavailable';
      FWorkspaceError := E.Message;
    end;
    on E: ENextPasError do
    begin
      FWorkspaceState := 'unavailable';
      FWorkspaceError := E.Message;
    end;
    on E: Exception do
    begin
      FWorkspaceState := 'unavailable';
      FWorkspaceError := E.Message;
    end;
  end;
end;

{ 装配会话（新建或恢复） + runtime + 流观察者 + 初始镜像
  分层收敛：config/workspace/provider 经 runtime 快照面注入，tui 不直连
  L2 实现（config/workspace/restore/permission/provider.fake），仅经
  session + runtime 完成装配；会话恢复/装配编排居此，工作树只读派生交
  RefreshWorkspaceView，provider 装配交 AssembleBridgeProvider，镜像刷新
  交 SetMirror（职责分离，不集于一体）；失败路径保留可用性，资源异常完整 }
procedure TRuntimeBridge.NewBound(const ASessionId: string);
var
  LForeign: TSession;
  LReqP, LReqM, LRecTxt, LReqTxt, LExecNote: string;
  LEffProv, LProvNote: string;
  LProfileStr: string;
  LOldSession: TSession;
  LOldRuntime: TRuntime;
begin
  LOldSession := FSession;
  LOldRuntime := FRuntime;
  FSession := nil;
  FRuntime := nil;
  ResolvePendingConfirm(False, '');   { B3a：换绑无在飞 turn，残留待决一律拒绝 }
  FWorkspaceState := '';
  FWorkspaceActive := '';
  FWorkspaceNote := '';
  FWorkspaceError := '';
  LForeign := nil;
  if (ASessionId <> '') and
    not SessionExists(FHome, EncodeWorkspaceKey(FRoot), ASessionId) then
  begin
    try
      LForeign := LoadSessionById(FHome, ASessionId);
    except
      on E: ECore do
        LForeign := nil;
      on E: Exception do
        LForeign := nil;
    end;
  end;
  try
    if LForeign <> nil then
      FSession := LForeign
    else
      FSession := OpenOrCreateSession(FHome, FRoot, ASessionId);
    FRuntime := TRuntime.Create;
    try
      FRuntime.BindSession(FSession, False);
      if FConfig <> nil then
        FRuntime.ApplyConfig(FConfig);
      if FProfileOverride <> '' then
        LProfileStr := FProfileOverride
      else if FConfig <> nil then
        LProfileStr := FConfig.GetStr('permission.profile')
      else
        LProfileStr := '';
      FRuntime.EnablePhase3ToolsWithProfile(LProfileStr, FConfig);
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
        LOldRuntime.SetAssistantStreamCallback(nil);
        LOldRuntime.SetRetryNoteCallback(nil);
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
    LOldRuntime.SetAssistantStreamCallback(nil);
    LOldRuntime.SetRetryNoteCallback(nil);
    LOldRuntime.Free;
  end;
  if (LOldSession <> nil) and (LOldSession <> FSession) then
    LOldSession.Free;
  { 会话恢复/装配与只读派生分离：git 发现经 RefreshWorkspaceView 唯一触点 }
  FWorkspaceState := '';
  FWorkspaceActive := '';
  RefreshWorkspaceView;
  if FSession.Root <> '' then
    FRuntime.SetLogicalRoot(FSession.Root)
  else
    FRuntime.SetLogicalRoot(FRoot);
  FExecContextNote := '';
  if FConfig <> nil then
  begin
    LReqP := LProfileStr;
    if LReqP = '' then
      LReqP := 'unspecified';
    LReqM := SandboxModeToStr(ParseSandboxMode(FConfig.GetStr('tools.sandbox')));
    if not CompareResumeExecContext(FSession.SandboxProfile, FSession.SandboxMode,
      LReqP, LReqM, LRecTxt, LReqTxt, LExecNote) then
      FExecContextNote := LExecNote;
    FSession.RecordExecContext(LReqP, LReqM);
  end;
  FProvider := AssembleBridgeProvider;
  FRuntime.SetProvider(FProvider);
  { B193: 生效 provider 记录 + 漂移告知（B188 CLI 面同族；TUI 无显式旗标，
    取 warn-and-adopt（执行上下文 note 同形），不拒绑；未记录恒一致） }
  LEffProv := ConfiguredProviderName;
  if not CompareResumeProvider(FSession.ProviderName, LEffProv, LProvNote) then
  begin
    if FExecContextNote <> '' then
      FExecContextNote := FExecContextNote + '; ';
    FExecContextNote := FExecContextNote + LProvNote;
  end;
  FSession.RecordProvider(LEffProv);
  FRuntime.SetAssistantStreamCallback(@BridgeDelta);
  FRuntime.SetTurnRestartCallback(@BridgeTurnRestart);
  FRuntime.SetRetryNoteCallback(@BridgeRetryNote);
  FRuntime.SetConfirmCallback(@BridgeConfirmProc);   { B3a：doom-loop/工具确认进模态 }
  SetMirror;
  LoadUiFoldCache;
end;

{ M7×D19 刀 3+4：工作树恢复状态——UI 状态条展示面（UI 线程读，NewBound 同线程写，
  无竞争）。成功 → WorktreeStateToStr(bound_main/bound_worktree) + active/note；
  失败 → 'unavailable' + error。Note 拼接工作树 note/error + 执行上下文漂移 note
  （后者独立保存，工作树失败不吞上下文告知） }
function TRuntimeBridge.WorkspaceInfo: TTuiWorkspaceInfo;
begin
  Result := Default(TTuiWorkspaceInfo);
  if FWorkspaceState = 'unavailable' then
  begin
    Result.State := 'unavailable';
    Result.Note := FWorkspaceError;
  end
  else
  begin
    Result.State := FWorkspaceState;
    Result.Active := FWorkspaceActive;
    Result.Note := FWorkspaceNote;
  end;
  if FExecContextNote <> '' then
  begin
    if Result.Note <> '' then
      Result.Note := Result.Note + '; ';
    Result.Note := Result.Note + FExecContextNote;
  end;
end;

{ S41：读当前绑定会话 ui.json → FUiFoldIds 缓存（协议
  ("v":1,"folds":[...])；与 events.jsonl/meta.json 同目录同构）。
  不存在/坏文件/>1MiB → 空缓存（fail-soft：全展开语义）；IO 异常静默。 }
procedure TRuntimeBridge.LoadUiFoldCache;
var
  LPath: string;
  LIds: TuiFoldIdArray;
  LErr: string;
begin
  FUiFoldIds := nil;
  if FSession = nil then
    Exit;
  LPath := PathJoin2(
    SessionPersistPath(FHome, EncodeWorkspaceKey(FRoot), FSession.Id),
    'ui.json');
  try
    if not Exists(LPath) then
      Exit;
    if FileSize(LPath) > kFoldMaxBytes then
      Exit;
    if TuiTryFoldIdsFromJson(ReadFileText(LPath), LIds, LErr) then
      FUiFoldIds := LIds;
  except
    on E: ECore do
      ;                      { 坏文件/IO/权限/TOCTOU 失败 → 保持空（fail-soft） }
    on E: ENextPasError do
      ;
  end;
end;

{ 镜像刷新：turn 线程 / 装配线程调用；锁内整体赋值防撕裂 }
procedure TRuntimeBridge.SetMirror;
begin
  FLock.Acquire;
  try
    FMirror := FRuntime.GetState;
    Inc(FVersion);
  finally
    FLock.Release;
  end;
end;

{ K65：delta 镜像刷新语义（否则 turn 中状态快照陈旧，状态行冻结在 Idle）；
  K66：按 kind 分流——thinking_delta 入思考通道，text_delta 入文本通道，
  其余 delta 不入通道 }
procedure TRuntimeBridge.AppendStreamDelta(const ADelta: TStreamDelta);
begin
  FLock.Acquire;
  try
  { K71：挂起换装消费——重启后首个流式 delta 到达时原子清旧草稿再入新文。
    只对流式内容类 delta 消费（其余 kind 不动通道，标志保留待首帧） }
  if FStreamPendingWipe and
     ((ADelta.Kind = sdkTextDelta) or (ADelta.Kind = sdkThinkingDelta)) then
  begin
    FStreamText := '';
    FStreamThink := '';
    FStreamPhase := spNone;
    FStreamPendingWipe := False;
  end;
  case ADelta.Kind of
    sdkThinkingDelta:
      begin
        FStreamThink := FStreamThink + ADelta.Text;
        FStreamPhase := spThinking;
      end;
    sdkTextDelta:
      begin
        FStreamText := FStreamText + ADelta.Text;
        FStreamPhase := spText;
      end;
  else
    ; { 其余 kind 不入通道（K66 分流之上已过滤标志消费） }
  end;
  FMirror := FRuntime.GetState;
  Inc(FVersion);
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.PollStreamTail(out AThink,
  AText: string): TStreamPhase;
begin
  FLock.Acquire;
  try
    AThink := FStreamThink;
    AText := FStreamText;
    Result := FStreamPhase;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.ClearStreamText;
begin
  FLock.Acquire;
  try
    if (FStreamText <> '') or (FStreamThink <> '') or
       (FStreamPhase <> spNone) or FStreamPendingWipe then
    begin
      FStreamText := '';
      FStreamThink := '';
      FStreamPhase := spNone;
      FStreamPendingWipe := False;   { K71：清通道即撤销挂起换装 }
      Inc(FVersion);
    end;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.MarkStreamPendingWipe;
begin
  { K71：只置标志不清屏——旧草稿冻结在屏（观感连续），新流首帧原子换装 }
  FLock.Acquire;
  try
    if not FStreamPendingWipe then
    begin
      FStreamPendingWipe := True;
      Inc(FVersion);
    end;
  finally
    FLock.Release;
  end;
end;

procedure TRuntimeBridge.RunTurnAsync(const AText: string);
var
  Refs: TTuiImageRefs;
  Msg: TMessage;
  LText, LUri: string;
  I, LKept: Integer;

  { 单个占位符附件读取 → data URI；失败 False（调用方剥占位符） }
  function LoadRef(const APath: string; out AUri: string): Boolean;
  var
    LMime2: string;
    LB: TBytes;
  begin
    Result := False;
    LMime2 := TuiImageMimeOfPath(APath);
    if (LMime2 = '') or (not FileExists(APath))
       or (FileSize(APath) > kTuiImageMaxFileBytes) then
      Exit;
    try
      LB := ReadFile(APath);
    except
      on E: EIOError do Exit;
      on E: EArgumentError do Exit;
    end;
    if System.Length(LB) = 0 then
      Exit;
    AUri := 'data:' + LMime2 + ';base64,' + Base64Encode(LB);
    Result := True;
  end;

begin
  try
    { 刀 57：占位符 → 读文件 → data URI 图文消息（锚 grok
      build_content_blocks——附件成功才带 image block、失败剥占位符；
      wire 文本保留成功占位符 = LLM 可读引用标记） }
    Refs := TuiExtractImagePlaceholders(AText);
    if System.Length(Refs) > 0 then
    begin
      LText := AText;
      Msg := Default(TMessage);
      Msg.Role := mrUser;
      SetLength(Msg.Parts, 1);
      LKept := 0;
      for I := 0 to System.Length(Refs) - 1 do
        if LoadRef(Refs[I].Path, LUri) then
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
        FError := E.Message;
      finally
        FLock.Release;
      end;
    end;
    on E: Exception do
    begin
      FLock.Acquire;
      try
        FError := 'runtime error: ' + E.Message;
      finally
        FLock.Release;
      end;
    end;
  end;
  try
    FinishTurn;
  except
    on E: ECore do
      ;
    on E: ENextPasError do
      ;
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
    FError := '';
    { K65：新 turn 从空通道开始（防上轮残留）；已持锁，内联不清空方法 }
    { 锁内联清双通道（不可调 ClearStreamText——重入锁 EDEADLK，K65 教训） }
    if (FStreamText <> '') or (FStreamThink <> '') or
       (FStreamPhase <> spNone) or FStreamPendingWipe then
    begin
      FStreamText := '';
      FStreamThink := '';
      FStreamPhase := spNone;
      FStreamPendingWipe := False;
      Inc(FVersion);
    end;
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
  FLock.Acquire;
  try
    if FBusy then
      Exit;
    FBusy := True; { 换绑期间视作忙，防 RunRequest 抢占旧 FRuntime }
  finally
    FLock.Release;
  end;
  try
    NewBound(AId);
  finally
    FLock.Acquire;
    try
      FBusy := False;
    finally
      FLock.Release;
    end;
  end;
end;

{ S36：/new——新建会话（空 id = 全新会话；语义同 ResumeSession：
  turn 中不换；换绑后镜像刷新 → UI 空会话 + 新 id） }
procedure TRuntimeBridge.NewSession;
begin
  FLock.Acquire;
  try
    if FBusy then
      Exit;
    FBusy := True;
  finally
    FLock.Release;
  end;
  try
    NewBound('');
  finally
    FLock.Acquire;
    try
      FBusy := False;
    finally
      FLock.Release;
    end;
  end;
end;

{ S37：/continue——重发最后一条用户文本（新 turn）；无消息静默 }
procedure TRuntimeBridge.ContinueRun;
var
  LI, LP: Integer;
  LText: string;
  M: TMessage;
begin
  if FSession = nil then
    Exit;
  LText := '';
  for LI := FSession.MessageCount - 1 downto 0 do
  begin
    M := FSession.GetMessage(LI);
    if M.Role <> mrUser then
      Continue;
    for LP := 0 to High(M.Parts) do
      if M.Parts[LP].Kind = pkText then
        LText := LText + M.Parts[LP].Text;
    if LText <> '' then
      Break;
  end;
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
    if FOptBusy then
      Exit;                     { 上次优化未回：忽略重入 }
    FOptBusy := True;
    FOptOk := False;
    FOptResult := '';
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
  LTrace: string;
  C: ILLMCompletion;
  D: specialize TArray<TStreamDelta>;
  LI: Integer;
begin
  if FProvider = nil then
  begin
    SetOptimizeDone('', False);
    Exit;
  end;
  LOk := False;
  LTrace := '';
  try
    C := FProvider.ChatCompletion(
      [MakeTextMessage('opt', mrSystem,
         '你是提示词优化器。把用户输入改写为更清晰、具体、可执行的提示词，' +
         '只输出优化后的文本本身，不要解释。'),
       MakeTextMessage('opt', mrUser, AText)], []);
    D := DrainCompletion(C);
    for LI := 0 to System.Length(D) - 1 do
      if D[LI].Kind = sdkTextDelta then
        LTrace := LTrace + D[LI].Text;
    LOk := LTrace <> '';
  except
    on E: ECore do
    begin
      LTrace := '';
      LOk := False;
    end;
    on E: ENextPasError do
    begin
      LTrace := '';
      LOk := False;
    end;
  end;
  SetOptimizeDone(LTrace, LOk);
end;

procedure TRuntimeBridge.SetOptimizeDone(const AOut: string; AOk: Boolean);
begin
  FLock.Acquire;
  try
    FOptResult := AOut;
    FOptOk := AOk;
    Inc(FOptVersion);
    FOptBusy := False;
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
    if FOptVersion = FOptSeenVersion then
      Exit;
    AText := FOptResult;
    AOk := FOptOk;
    FOptSeenVersion := FOptVersion;
    Result := True;
  finally
    FLock.Release;
  end;
end;
{ B3a：解决待决 confirm（应答/取消/退出/销毁/换绑共用；无待决 no-op） }
procedure TRuntimeBridge.ResolvePendingConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  FLock.Acquire;
  try
    if not FConfirmPending then
      Exit;
    FConfirmPending := False;
    FConfirmAnswered := True;
    FConfirmApproved := AApproved;
    FConfirmFeedback := AFeedback;
    if FConfirmEvent <> nil then
      FConfirmEvent.SetEvent;
  finally
    FLock.Release;
  end;
end;

{ B3a：confirm 阻塞问询（turn 线程）。True = 主循环已应答；
  False = fail-closed 未应答（重入/未装配/退出/超时；调用方按拒绝收尾）。
  等待时不持 FLock（主循环应答需拿锁）；manual-reset 事件只由解决路径置位。
  有界等待：WaitTimeout 切片（10ms 起指数退避至 100ms 帽）+ 120s 总超时
  fail-closed；每片复查 Answered/Quit（防 Reset/解决竞态丢唤醒，Quit 先行
  即使事件未置位亦放行）；无堆分配、零拷贝（栈上标量 + 锁守卫复用）。
  二元取舍：codex 三档 approve/edit/deny、grok 全键盘三键超出既有
  TConfirmCallback 二元契约，取 y/n 二元（opencode 二元同构）。 }
function TRuntimeBridge.AskConfirm(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
const
  kSliceMsInit = 10;
  kSliceMsMax = 100;
  kMaxWaitMs = 120000;
var
  LSliceMs, LElapsedMs: Int64;
begin
  AApproved := False;
  AFeedback := '';
  Result := False;
  FLock.Acquire;
  try
    if (FConfirmEvent = nil) or FConfirmPending then
      Exit;
    FConfirmPending := True;
    FConfirmAnswered := False;
    FConfirmApproved := False;
    FConfirmFeedback := '';
    FConfirmTool := AToolName;
    FConfirmReason := AReason;
    FConfirmEvent.Reset;
    if FQuit then
    begin
      FConfirmPending := False;
      FConfirmAnswered := True;
      FConfirmApproved := False;
      if FConfirmEvent <> nil then
        FConfirmEvent.SetEvent;
      Exit(False);
    end;
  finally
    FLock.Release;
  end;
  LSliceMs := kSliceMsInit;
  LElapsedMs := 0;
  while True do
  begin
    FConfirmEvent.WaitTimeout(LSliceMs * 1000000);
    FLock.Acquire;
    try
      if FConfirmAnswered then
      begin
        AApproved := FConfirmApproved;
        AFeedback := FConfirmFeedback;
        Result := True;
        Exit;
      end;
      if FQuit then
      begin
        FConfirmPending := False;
        FConfirmAnswered := True;
        FConfirmApproved := False;
        Exit(False);
      end;
    finally
      FLock.Release;
    end;
    Inc(LElapsedMs, LSliceMs);
    if LElapsedMs >= kMaxWaitMs then
    begin
      ResolvePendingConfirm(False, '');
      Exit(False);
    end;
    if LSliceMs < kSliceMsMax then
    begin
      LSliceMs := LSliceMs * 2;
      if LSliceMs > kSliceMsMax then
        LSliceMs := kSliceMsMax;
    end;
  end;
end;

function TRuntimeBridge.PollConfirm(out ATool, AReason: string): Boolean;
begin
  FLock.Acquire;
  try
    Result := FConfirmPending;
    ATool := FConfirmTool;
    AReason := FConfirmReason;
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

procedure TRuntimeBridge.RequestStatus;
begin
  SetMirror;                  { 兜底刷新；turn 中镜像已持续更新 }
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
  FLock.Acquire;
  try
    if FVersion = FSeenVersion then
      Exit;
    Snap := FMirror;
    FSeenVersion := FVersion;
    Result := True;
  finally
    FLock.Release;
  end;
end;

function TRuntimeBridge.ListRecent: TSessionMetaArray;
var
  LAll, LOut: TSessionMetaArray;
  LKeys, LDirs: TStringArray;
  LBuckets: array of TSessionMetaArray;
  LI, LN, LP, LD, LTotal, LPos: Integer;
  LCurKey: string;

  { 已选出集中是否已有此 id（K94 合并去重：排序后首见 = UpdatedAt 最新） }
  function Seen(const AId: string): Boolean;
  var
    I: Integer;
  begin
    Result := False;
    for I := 0 to LN - 1 do
      if LOut[I].Id = AId then
        Exit(True);
  end;

begin
  { picker 数据 = 只读磁盘快照；不在飞 turn 上跑也不侵入 turn 状态。
    K94 多根聚合投影：注册表就位且当前根隶属项目 P 且 P 登记 >1 目录 →
    跨 P 全部目录合并最近会话（每桶取 32 → session 域单源排序 UpdatedAt
    降序 → 同 id 去重取最新 → 剔空（S35 语义保持）→ 帽 32）；无注册表/
    未隶属/单目录项目 → 单桶原路径零回归。帽从「先帽后滤」改「先滤后帽」：
    合并面不比单桶少显示条目（有意为之）。恢复侧配套外桶回退见 NewBound
    性能：零拷贝/复用——预分配 LAll(LTotal) 一次 + 批量拷贝（无 N 次 IO 扩容），
    LOut 预分配 Length(LAll) 后按 LN 截断（无 O(total²) SetLength 拷贝）。 }
  LCurKey := EncodeWorkspaceKey(FRoot);
  LAll := nil;
  LDirs := nil;
  if FRegistry <> nil then
  begin
    LKeys := FRegistry.ProjectKeys;
    for LP := 0 to System.Length(LKeys) - 1 do
      if FRegistry.Contains(LKeys[LP], LCurKey) then
      begin
        LDirs := FRegistry.ListDirectories(LKeys[LP]);
        Break;
      end;
    if System.Length(LDirs) > 1 then
    begin
      SetLength(LBuckets, System.Length(LDirs));
      LTotal := 0;
      for LD := 0 to System.Length(LDirs) - 1 do
      begin
        LBuckets[LD] := ListSessionsRecent(FHome, LDirs[LD], 32, False);
        Inc(LTotal, System.Length(LBuckets[LD]));
      end;
      SetLength(LAll, LTotal);
      LPos := 0;
      for LD := 0 to System.Length(LBuckets) - 1 do
        for LI := 0 to System.Length(LBuckets[LD]) - 1 do
        begin
          LAll[LPos] := LBuckets[LD][LI];
          Inc(LPos);
        end;
    end;
  end;
  if System.Length(LDirs) <= 1 then
    LAll := ListSessionsRecent(FHome, LCurKey, 32, False)
  else
    SortSessionsByUpdatedDesc(LAll);

  { 去重/过滤：预分配 LOut = LAll 长度（上限），一次拷贝后按有效 LN 截断 }
  SetLength(LOut, System.Length(LAll));
  LN := 0;
  for LI := 0 to High(LAll) do
  begin
    { S35：剔除空会话（msgs=0 无恢复价值）；K94：同 id 去重取最新 }
    if (LAll[LI].MessageCount > 0) and not Seen(LAll[LI].Id) then
    begin
      LOut[LN] := LAll[LI];
      Inc(LN);
    end;
  end;
  if LN > 32 then
    LN := 32;
  SetLength(LOut, LN);
  Result := LOut;
end;

function TRuntimeBridge.DeleteSessionById(const AId: string): Boolean;
begin
  { K62：守卫链——空 Id / 绑定中会话 / turn 中一律拒绝；
    其余走磁盘删除（meta+events+ui 清理语义由 code888.session 定义） }
  Result := False;
  if AId = '' then
    Exit;
  if (FRuntime <> nil) and (AId = FRuntime.CurrentSessionId) then
    Exit;
  FLock.Acquire;
  try
    if FBusy then
      Exit;
  finally
    FLock.Release;
  end;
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
  if (FRuntime <> nil) and (AId = FRuntime.CurrentSessionId) then
  begin
    FRuntime.SetSessionTitle(ANewTitle);
    Exit(True);
  end;
  Result := RenameSession(FHome, EncodeWorkspaceKey(FRoot), AId, ANewTitle);
end;

{ K93：迁移目标路径规整单点——trim → 绝对化（相对输入按进程 cwd 展开）
  → 去尾分隔符（根 '/' 除外）。未登记路径由注册表 Contains 守卫拒收 }
function NormalizeMoveDstRoot(const APath: string): string;
begin
  Result := FsPathAbs(Trim(APath));
  if System.Length(Result) > 1 then
    Result := FsPathTrimSep(Result);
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
  if (FRuntime <> nil) and (ASrcId = FRuntime.CurrentSessionId) then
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
      try
        Result := MoveSessionWithChanges(FHome, FRegistry, FGitMgr,
          ASrcKey, ASrcId, NormalizeMoveDstRoot(ADstRoot), LSrcDir);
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
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(FUiFoldIds));
  for LI := 0 to System.Length(FUiFoldIds) - 1 do
    Result[LI] := FUiFoldIds[LI];
end;

{ S41 折叠持久化写回：FoldTree → 当前绑定会话 ui.json。
  WriteAtomic 原子写 + 目录保底 MkdirAll；失败静默（无日志通道，
  WARN 语义）不崩 UI——下一 tick diff 仍会再试（幂等重试）。
  写成功后同步缓存 = 盘上内容，后续 diff 不再重复写。 }
procedure TRuntimeBridge.SaveUiFoldState(const AIds: array of string);
var
  LDir, LPath: string;
  LI: Integer;
begin
  if FSession = nil then
    Exit;
  LDir := SessionPersistPath(FHome, EncodeWorkspaceKey(FRoot), FSession.Id);
  LPath := PathJoin2(LDir, 'ui.json');
  try
    MkdirAll(LDir);
    WriteAtomic(LPath, StringToUTF8Bytes(TuiFoldIdsToJson(AIds)));
    FUiFoldIds := nil;
    System.SetLength(FUiFoldIds, System.Length(AIds));
    for LI := 0 to System.Length(AIds) - 1 do
      FUiFoldIds[LI] := AIds[LI];
  except
    on E: ECore do
      ;                     { 失败静默；保持旧缓存 → 下 tick 重试 }
    on E: ENextPasError do
      ;
  end;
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
  LPath := TuiResolveListDirBase(FRoot, ABase);
  { S39+：目录不存在/无权限 → 空候选（fail-soft）——此前 ENotFoundError
    从补全路径穿透到主循环直接崩 TUI（真机：composer 文本后按 '/' 形成
    "cx/" 路径 token → opendir cx/ 抛未捕获异常） }
  try
    LAll := FsReadDir(LPath);
  except
    on E: ECore do
      Exit;  { S39 fail-soft：任何 FsReadDir 异常均为空候选，不穿透主循环 }
    on E: ENextPasError do
      Exit;  { 同上（新 core 异常根；c/ 不存在即此分支） }
  end;
  LN := 0;
  for LI := 0 to System.Length(LAll) - 1 do
  begin
    if LAll[LI].Name = '' then
      Continue;
    if LAll[LI].Name[1] = '.' then
      Continue;                 { 隐藏文件/目录剔除 }
    if LN >= kMaxEntries then
      Break;
    System.SetLength(Result, LN + 1);
    Result[LN].Name := LAll[LI].Name;
    Result[LN].IsDir := LAll[LI].IsDir;
    Inc(LN);
  end;
end;

end.