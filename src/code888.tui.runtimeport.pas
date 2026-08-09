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
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread,
  code888.protocol,
  code888.provider,
  code888.provider.fake,
  code888.session,
  code888.runtime,
  code888.tui.port;

type
  { 运行时桥：IRuntimePort 真实现 + UI 侧轮询入口 }
  TRuntimeBridge = class(TInterfacedObject, IRuntimePort)
  private
    FHome: string;
    FRoot: string;
    FSession: TSession;
    FRuntime: TRuntime;
    FLock: INativeMutex;
    FMirror: TSessionSnapshot;
    FVersion: Int64;
    FSeenVersion: Int64;
    FBusy: Boolean;
    FError: string;
    FQuit: Boolean;
    FPool: IThreadPool;
    procedure NewBound(const ASessionId: string);
    procedure SetMirror;
    procedure RunTurnAsync(const AText: string);
    procedure FinishTurn;
  public
    constructor Create(const AHome, ARoot: string);
    destructor Destroy; override;
    { IRuntimePort }
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure RequestStatus;
    procedure Quit;
    { UI 循环轮询：版本推新 → 换出最新快照（True）并标已读 }
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    { S24 会话 picker 数据：当前根下最近会话（只读磁盘；锁内短操作） }
    function ListRecent: TSessionMetaArray;
    property IsBusy: Boolean read FBusy;
    property ErrorText: string read FError;
    property QuitRequested: Boolean read FQuit;
  end;

implementation

{ 池任务载荷：SubmitDirect 要求 AData 存活到任务完成 → 堆分配
  （server.daemon 的 TTurnArgs 同款模式） }
type
  PTurnArgs = ^TTurnArgs;
  TTurnArgs = record
    Bridge: TRuntimeBridge;
    Text: string;
  end;

{ threadvar 桥引用：turn 任务线程内流回调取本桥（server.agent 同款模式） }
threadvar
  GBridge: TRuntimeBridge;

{ 流观察者回调（TRuntime 要求全局过程，不能是方法） }
procedure BridgeDelta(const ADelta: TStreamDelta);
begin
  if GBridge <> nil then
    GBridge.SetMirror;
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

constructor TRuntimeBridge.Create(const AHome, ARoot: string);
begin
  inherited Create;
  FHome := AHome;
  FRoot := ARoot;
  FLock := Mutex;
  FPool := ThreadPool(1);
  { 初始装配：UI 首帧即有快照（空会话 / 后续可换）}
  NewBound('');
end;

destructor TRuntimeBridge.Destroy;
begin
  if FRuntime <> nil then
  begin
    FRuntime.RequestCancel;   { 打断在飞 turn，随后等任务收尾 }
    FPool.WaitAllTimeout(10000000000);   { 10s 上限；fake 立即返回 }
    FRuntime.SetAssistantStreamCallback(nil);
    FRuntime.Free;
  end;
  FSession.Free;
  inherited Destroy;
end;

{ 装配会话（新建或恢复） + runtime + 流观察者 + 初始镜像 }
procedure TRuntimeBridge.NewBound(const ASessionId: string);
begin
  if FSession <> nil then
    FSession.Free;
  if FRuntime <> nil then
  begin
    FRuntime.SetAssistantStreamCallback(nil);
    FRuntime.Free;
  end;
  FSession := OpenOrCreateSession(FHome, FRoot, ASessionId);
  FRuntime := TRuntime.Create;
  FRuntime.BindSession(FSession, False);
  if ProviderRegistered('fake') then
    FRuntime.SetProvider(ResolveProvider('fake'))
  else
    begin
      EnsureFakeRegistered;
      FRuntime.SetProvider(ResolveProvider('fake'));
    end;
  FRuntime.SetAssistantStreamCallback(@BridgeDelta);
  SetMirror;
end;

{ 镜像刷新：turn 线程 / 装配线程调用；锁内整体赋值防撕裂 }
procedure TRuntimeBridge.SetMirror;
var
  G: ILockGuard;
begin
  G := FLock.Lock;
  FMirror := FRuntime.GetState;
  Inc(FVersion);
end;

procedure TRuntimeBridge.RunTurnAsync(const AText: string);
var
  G: ILockGuard;
begin
  try
    FRuntime.RunTurnText(AText);
  except
    on E: ECore do
    begin
      G := FLock.Lock;
      FError := E.Message;
      G := nil;
    end;
  end;
  FinishTurn;
end;

procedure TRuntimeBridge.FinishTurn;
var
  G: ILockGuard;
begin
  SetMirror;   { 终态快照（Idle / Failed）供 UI 状态条 }
  G := FLock.Lock;
  FBusy := False;
  G := nil;
end;

procedure TRuntimeBridge.RunRequest(const AText: string);
var
  G: ILockGuard;
  W: PTurnArgs;
begin
  if AText = '' then
    Exit;
  G := FLock.Lock;
  if FBusy then
    Exit;                     { turn 进行中：忽略重入 }
  FBusy := True;
  FError := '';
  G := nil;                   { 锁内不做事，先放开再发起 }
  { 会话已在 Create 装配；turn 直接跑 }
  New(W);
  W^.Bridge := Self;
  W^.Text := AText;
  FPool.SubmitDirect(W, @TurnTaskProc);
end;

procedure TRuntimeBridge.CancelRun;
begin
  if FRuntime <> nil then
    FRuntime.RequestCancel;
end;

procedure TRuntimeBridge.ResumeSession(const AId: string);
var
  G: ILockGuard;
begin
  if AId = '' then
    Exit;
  G := FLock.Lock;
  if FBusy then
    Exit;                     { turn 中不换会话 }
  G := nil;
  NewBound(AId);              { 镜像刷新 → UI 立即显示历史 }
end;

procedure TRuntimeBridge.RequestStatus;
begin
  SetMirror;                  { 兜底刷新；turn 中镜像已持续更新 }
end;

procedure TRuntimeBridge.Quit;
var
  G: ILockGuard;
begin
  G := FLock.Lock;
  FQuit := True;
end;

function TRuntimeBridge.PollSnapshot(out Snap: TSessionSnapshot): Boolean;
var
  G: ILockGuard;
begin
  Result := False;
  G := FLock.Lock;
  if FVersion = FSeenVersion then
    Exit;
  Snap := FMirror;
  FSeenVersion := FVersion;
  Result := True;
end;

function TRuntimeBridge.ListRecent: TSessionMetaArray;
begin
  { picker 数据 = 只读磁盘快照；不在飞 turn 上跑也不侵入 turn 状态 }
  Result := ListSessionsRecent(FHome, EncodeWorkspaceKey(FRoot), 32, False);
end;

end.