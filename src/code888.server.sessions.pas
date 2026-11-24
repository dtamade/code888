{ MC1.2: daemon-scoped session ownership. Connections retain owner leases;
  payloads retain runtime/session/hooks. No connection credential or sink lives
  here. Creation claims precede all disk/bind work; operation references, not a
  forcibly released FIFO ticket, delimit the actual runtime execution window. }
unit code888.server.sessions;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  code888.session,
  code888.runtime,
  code888.hooks,
  code888.config,
  code888.provider,
  code888.server.gate,
  code888.server.approval,
  code888.server.breakpoint,
  code888.server.eventhub;

const
  kServerSessionMaxOwners = 4096;
  kServerSessionInitWaitNs: Int64 = 30000000000;

type
  TServerSessionEventRoute = procedure(const AId, AKind, APayload: string);
  TServerSessionOptions = record
    Gates: TSessionGateTable;
    Config: TConfig;
    Approvals: TApprovalRegistry;
    Breakpoints: TBreakpointTable;
    ProviderName: string;
    ProviderOverride: TLLMProvider;
    ToolsEnabled: Boolean;
    EventHub: TEventHub;
    StopEvent: IEvent;
  end;

  IServerSessionPayload = interface
    function GetSession: TSession;
    function GetRuntime: TRuntime;
    function GetHooks: THookRegistry;
    property Session: TSession read GetSession;
    property Runtime: TRuntime read GetRuntime;
    property Hooks: THookRegistry read GetHooks;
  end;
  IServerSessionOwner = interface;
  { MC1.4 K2b：在飞操作附件（重试连接挂到原操作终态）。owner 域只持列表、
    锁外触发；投递机制（换请求 id 回投本连接出站）归 agent 域实现——
    sessions 不引入 rpc 类型，保持传输无关。 }
  IServerOperationAttachment = interface
    procedure NotifyDone(const AResponseJson: string);
    procedure NotifyError(ACode: Integer; const AMessage: string);
  end;
  IServerSessionOperation = interface
    function GetOwner: IServerSessionOwner;
    function GetToken: Int64;
    function GetCancelTarget: IGateCancelTarget;
    function GetCancelRequested: Boolean;
    procedure LockForExecution;
    property Owner: IServerSessionOwner read GetOwner;
    property Token: Int64 read GetToken;
    property CancelTarget: IGateCancelTarget read GetCancelTarget;
    property CancelRequested: Boolean read GetCancelRequested;
  end;
  IServerSessionOwner = interface
    function GetId: string;
    function GetRoot: string;
    function GetPayload: IServerSessionPayload;
    function GetEventCount: Int64;
    function GetIsBusy: Boolean;
    function PinRead: ILockGuard;
    procedure AssertRoot(const ARoot: string);
    function TryBeginOperation(out AOperation: IServerSessionOperation): Boolean;
    { MC1.4 K2b：操作幂等在飞面（FOperationMu 守护，与 TryBegin/End 同锁⇒
      附着对完成原子）。TryAttach命中在飞 admitted 条目→挂附件返 True；
      Admit 于真接受后、accepted 日志追加前登记（登记先于日志可见）；
      Resolve 于 done 追加后摘条目、锁外触发全部附件终态。 }
    function TryAttachOperation(const AOperationId: string;
      const AAttachment: IServerOperationAttachment): Boolean;
    procedure AdmitOperation(const AOperationId: string; AToken: Int64);
    procedure ResolveAdmittedOperation(const AOperationId: string;
      AOk: Boolean; const AResponseJson: string; ACode: Integer;
      const AMessage: string);
    { MC1.4 K3：turn 代际高水位（FOperationMu 守护）。裸 FToken 对每次排他
      操作递增（state/bind/cancel 皆推高），不能作审批代际判据；仅 turn 真
      接受点调 NoteTurnGeneration 录本 turn 租约 token。decide 校验/stale
      判定与 state 快照 generation 同源于此。 }
    procedure NoteTurnGeneration(AToken: Int64);
    function GetTurnGeneration: Int64;
    procedure ReplacePayload(const APayload: IServerSessionPayload;
      const AOperation: IServerSessionOperation);
    property Id: string read GetId;
    property Root: string read GetRoot;
    property Payload: IServerSessionPayload read GetPayload;
    property EventCount: Int64 read GetEventCount;
    property IsBusy: Boolean read GetIsBusy;
    property TurnGeneration: Int64 read GetTurnGeneration;
  end;
  TServerSessionOwners = array of IServerSessionOwner;
  TServerSessionBuilder = reference to function: IServerSessionPayload;

  IServerSessionRegistry = interface
    function GetHome: string;
    function GetOptions: TServerSessionOptions;
    function GetCount: Integer;
    function GetEventFailures: Int64;
    function AdoptPayload(var ASession: TSession; var ARuntime: TRuntime;
      var AHooks: THookRegistry): IServerSessionPayload;
    function AcquireExisting(const AId: string): IServerSessionOwner;
    function AcquireOrCreate(const AId, ARoot: string;
      const ABuilder: TServerSessionBuilder): IServerSessionOwner;
    function SnapshotOwners: TServerSessionOwners;
    procedure SetEventHub(AHub: TEventHub);
    procedure BeginShutdown;
    function WaitQuiescent(ATimeoutNs: Int64): Boolean;
    property Home: string read GetHome;
    property Options: TServerSessionOptions read GetOptions;
    property Count: Integer read GetCount;
    property EventFailures: Int64 read GetEventFailures;
  end;

function NewServerSessionRegistry(const AHome: string;
  const AOptions: TServerSessionOptions; ARoute: TServerSessionEventRoute = nil;
  AMaxOwners: Integer = kServerSessionMaxOwners): IServerSessionRegistry;

implementation

uses
  nextpas.core.exception;

type
  { Shared independently of the registry: pinned payloads may outlive its last
    connection. Registry close disables routing before caller-owned hub teardown. }
  TSessionContext = class(TInterfacedObject)
  private
    FMu, FEventMu: INativeMutex;
    FIdle: IEvent;
    FOptions: TServerSessionOptions;
    FOwnApprovals, FOwnBreakpoints, FClosing: Boolean;
    FWork, FEventFailures: Int64;
    FHub: TEventHub;
    FRoute: TServerSessionEventRoute;
  public
    constructor Create(const AOptions: TServerSessionOptions;
      ARoute: TServerSessionEventRoute);
    destructor Destroy; override;
    function StartWork: Boolean;
    procedure EndWork;
    procedure Close;
    procedure DisableEvents;
    procedure Publish(const AId, AKind, APayload: string);
    procedure AttachHub(AHub: TEventHub);
    function Options: TServerSessionOptions;
    function EventFailures: Int64;
  end;

  TSessionPayload = class(TInterfacedObject, IServerSessionPayload)
  private
    FContextRef: IInterface;
    FContext: TSessionContext;
    FSession: TSession;
    FRuntime: TRuntime;
    FHooks: THookRegistry;
    procedure Observe(const AId, AKind, APayload: string);
  public
    constructor Create(AContext: TSessionContext; const ARef: IInterface;
      ASession: TSession; ARuntime: TRuntime; AHooks: THookRegistry);
    destructor Destroy; override;
    function GetSession: TSession;
    function GetRuntime: TRuntime;
    function GetHooks: THookRegistry;
  end;

  TSessionOwner = class;
  TSessionOperation = class(TInterfacedObject, IServerSessionOperation,
    IGateCancelTarget)
  private
    FOwner: TSessionOwner;
    FOwnerRef: IServerSessionOwner;
    FToken: Int64;
    FExecutionPayload: IServerSessionPayload;
  public
    constructor Create(AOwner: TSessionOwner;
      const ARef: IServerSessionOwner; AToken: Int64);
    destructor Destroy; override;
    function GetOwner: IServerSessionOwner;
    function GetToken: Int64;
    function GetCancelTarget: IGateCancelTarget;
    function GetCancelRequested: Boolean;
    procedure LockForExecution;
    procedure RequestCancel;
  end;

  TSessionOwner = class(TInterfacedObject, IServerSessionOwner)
  private
    FId, FRoot, FError: string;
    FContextRef: IInterface;
    FContext: TSessionContext;
    FPayload: IServerSessionPayload;
    FPayloadMu, FOperationMu, FReadyMu: INativeMutex;
    FDataLock: IRWLock;
    FReady: IEvent;
    FReadyState: Integer;
    FActive, FCancelRequested, FExecuting: Boolean;
    FToken: Int64;
    { MC1.4 K3：turn 代际高水位（仅 turn 真接受点 Note；与裸 FToken 分家——
      state/bind/cancel 操作推 FToken 不推此值）。FOperationMu 守护。 }
    FTurnGeneration: Int64;
    { MC1.4 K2b：admitted 单条目（TryBeginOperation 排他⇒至多一条在飞接受；
      FOperationMu 守护）。条目存在⇔已接受未 Resolve；EndOperation 安全网
      兜底意外路径（附件不永挂）。 }
    FAdmittedId: string;
    FAdmittedToken: Int64;
    FAdmittedAttachments: array of IServerOperationAttachment;
    procedure Complete(const APayload: IServerSessionPayload);
    procedure Fail(const AError: string);
    procedure AwaitReady;
    function IsReady: Boolean;
    procedure EndOperation(AToken: Int64);
    procedure BeginExecution(AToken: Int64);
    function CancelRequested(AToken: Int64): Boolean;
    procedure RequestCancel(AToken: Int64);
  public
    constructor Create(const AId, ARoot: string; AContext: TSessionContext;
      const AContextRef: IInterface);
    function GetId: string;
    function GetRoot: string;
    function GetPayload: IServerSessionPayload;
    function GetEventCount: Int64;
    function GetIsBusy: Boolean;
    function PinRead: ILockGuard;
    procedure AssertRoot(const ARoot: string);
    function TryBeginOperation(out AOperation: IServerSessionOperation): Boolean;
    function TryAttachOperation(const AOperationId: string;
      const AAttachment: IServerOperationAttachment): Boolean;
    procedure AdmitOperation(const AOperationId: string; AToken: Int64);
    procedure ResolveAdmittedOperation(const AOperationId: string;
      AOk: Boolean; const AResponseJson: string; ACode: Integer;
      const AMessage: string);
    procedure NoteTurnGeneration(AToken: Int64);
    function GetTurnGeneration: Int64;
    procedure ReplacePayload(const APayload: IServerSessionPayload;
      const AOperation: IServerSessionOperation);
  end;

  TRegistryEntry = record
    Id: string;
    Owner: IServerSessionOwner;
    Instance: TSessionOwner;  { protected by Owner reference, never independently owned }
  end;
  TSessionRegistry = class(TInterfacedObject, IServerSessionRegistry)
  private
    FHome: string;
    FMu: INativeMutex;
    FContext: TSessionContext;
    FContextRef: IInterface;
    FItems: array of TRegistryEntry;
    FMaxOwners: Integer;
    function FindLocked(const AId: string): Integer;
  public
    constructor Create(const AHome: string; const AOptions: TServerSessionOptions;
      ARoute: TServerSessionEventRoute; AMaxOwners: Integer);
    destructor Destroy; override;
    function GetHome: string;
    function GetOptions: TServerSessionOptions;
    function GetCount: Integer;
    function GetEventFailures: Int64;
    function AdoptPayload(var ASession: TSession; var ARuntime: TRuntime;
      var AHooks: THookRegistry): IServerSessionPayload;
    function AcquireExisting(const AId: string): IServerSessionOwner;
    function AcquireOrCreate(const AId, ARoot: string;
      const ABuilder: TServerSessionBuilder): IServerSessionOwner;
    function SnapshotOwners: TServerSessionOwners;
    procedure SetEventHub(AHub: TEventHub);
    procedure BeginShutdown;
    function WaitQuiescent(ATimeoutNs: Int64): Boolean;
  end;

constructor TSessionContext.Create(const AOptions: TServerSessionOptions;
  ARoute: TServerSessionEventRoute);
begin
  inherited Create;
  FMu := Mutex;
  FEventMu := Mutex;
  FIdle := Event;
  FIdle.SetEvent;
  FOptions := AOptions;
  FOwnApprovals := FOptions.Approvals = nil;
  if FOwnApprovals then FOptions.Approvals := TApprovalRegistry.Create;
  FOwnBreakpoints := FOptions.Breakpoints = nil;
  if FOwnBreakpoints then FOptions.Breakpoints := TBreakpointTable.Create;
  FHub := AOptions.EventHub;
  FRoute := ARoute;
end;

destructor TSessionContext.Destroy;
begin
  if FOwnApprovals then FOptions.Approvals.Free;
  if FOwnBreakpoints then FOptions.Breakpoints.Free;
  inherited Destroy;
end;

function TSessionContext.StartWork: Boolean;
begin
  FMu.Acquire;
  try
    Result := not FClosing;
    if Result then
    begin
      Inc(FWork);
      FIdle.Reset;
    end;
  finally FMu.Release; end;
end;

procedure TSessionContext.EndWork;
begin
  FMu.Acquire;
  try
    Dec(FWork);
    if FWork = 0 then FIdle.SetEvent;
  finally FMu.Release; end;
end;

procedure TSessionContext.Close;
begin
  FMu.Acquire;
  try FClosing := True; finally FMu.Release; end;
end;

procedure TSessionContext.DisableEvents;
begin
  FEventMu.Acquire;
  try
    FHub := nil;
    FRoute := nil;
  finally FEventMu.Release; end;
end;

procedure TSessionContext.AttachHub(AHub: TEventHub);
begin
  if AHub = nil then Exit;
  FEventMu.Acquire;
  try
    if (FHub <> nil) and (FHub <> AHub) then
      raise ESessionError.Create('session registry event hub mismatch');
    FHub := AHub;
  finally FEventMu.Release; end;
end;

function TSessionContext.Options: TServerSessionOptions;
begin
  Result := FOptions;
  FEventMu.Acquire;
  try Result.EventHub := FHub; finally FEventMu.Release; end;
end;

procedure TSessionContext.Publish(const AId, AKind, APayload: string);
var
  Route: TServerSessionEventRoute;
begin
  { Hub has no caller callbacks. Keep its borrowed pointer protected while
    publishing; arbitrary connection routing happens after releasing this lock. }
  FEventMu.Acquire;
  try
    Route := FRoute;
    if FHub <> nil then
    try
      FHub.Publish(AId, AKind, APayload);
    except
      on E: TObject do Inc(FEventFailures);
    end;
  finally FEventMu.Release; end;
  if Assigned(Route) then
  try
    Route(AId, AKind, APayload);
  except
    on E: TObject do
    begin
      FEventMu.Acquire;
      try Inc(FEventFailures); finally FEventMu.Release; end;
    end;
  end;
end;

function TSessionContext.EventFailures: Int64;
begin
  FEventMu.Acquire;
  try Result := FEventFailures; finally FEventMu.Release; end;
end;

constructor TSessionPayload.Create(AContext: TSessionContext;
  const ARef: IInterface; ASession: TSession; ARuntime: TRuntime;
  AHooks: THookRegistry);
begin
  inherited Create;
  FContextRef := ARef;
  FContext := AContext;
  FSession := ASession;
  FRuntime := ARuntime;
  FHooks := AHooks;
  FSession.EventObserver := @Observe;
end;

destructor TSessionPayload.Destroy;
begin
  try
    { Owner bridge remains valid while runtime emits session_end. }
    FRuntime.Free;
  finally
    try
      if FSession <> nil then FSession.EventObserver := nil;
      FSession.Free;
    finally FHooks.Free; end;
  end;
  inherited Destroy;
end;

procedure TSessionPayload.Observe(const AId, AKind, APayload: string);
begin
  FContext.Publish(AId, AKind, APayload);
end;

function TSessionPayload.GetSession: TSession;
begin Result := FSession; end;
function TSessionPayload.GetRuntime: TRuntime;
begin Result := FRuntime; end;
function TSessionPayload.GetHooks: THookRegistry;
begin Result := FHooks; end;

constructor TSessionOwner.Create(const AId, ARoot: string;
  AContext: TSessionContext; const AContextRef: IInterface);
begin
  inherited Create;
  FId := AId;
  FRoot := ARoot;
  FContext := AContext;
  FContextRef := AContextRef;
  FPayloadMu := Mutex;
  FOperationMu := Mutex;
  FReadyMu := Mutex;
  FDataLock := RWLock;
  FReady := Event;
end;

procedure TSessionOwner.Complete(const APayload: IServerSessionPayload);
begin
  if (APayload = nil) or (APayload.Session.Id <> FId) or
    (APayload.Session.Root <> FRoot) then
    raise ESessionError.Create('session builder identity mismatch');
  FPayloadMu.Acquire;
  try FPayload := APayload; finally FPayloadMu.Release; end;
  FReadyMu.Acquire;
  try
    FReadyState := 1;
    FReady.SetEvent;
  finally FReadyMu.Release; end;
end;

procedure TSessionOwner.Fail(const AError: string);
begin
  FReadyMu.Acquire;
  try
    FError := AError;
    FReadyState := -1;
    FReady.SetEvent;
  finally FReadyMu.Release; end;
end;

procedure TSessionOwner.AwaitReady;
begin
  if not FReady.WaitTimeout(kServerSessionInitWaitNs) then
    raise ESessionError.Create('session initialization timed out');
  FReadyMu.Acquire;
  try
    if FReadyState <> 1 then
      raise ESessionError.Create('session initialization failed: ' + FError);
  finally FReadyMu.Release; end;
end;

function TSessionOwner.IsReady: Boolean;
begin
  FReadyMu.Acquire;
  try Result := FReadyState = 1; finally FReadyMu.Release; end;
end;

function TSessionOwner.GetId: string;
begin Result := FId; end;
function TSessionOwner.GetRoot: string;
begin Result := FRoot; end;
function TSessionOwner.GetPayload: IServerSessionPayload;
begin
  FPayloadMu.Acquire;
  try Result := FPayload; finally FPayloadMu.Release; end;
end;

function TSessionOwner.GetEventCount: Int64;
var P: IServerSessionPayload;
begin
  P := GetPayload;
  Result := P.Session.SnapshotOf('').EventCount;
end;

function TSessionOwner.PinRead: ILockGuard;
begin Result := FDataLock.ReadLock; end;

procedure TSessionOwner.AssertRoot(const ARoot: string);
begin
  { Empty means no workspace assertion when attaching an existing identity.
    Do not normalize paths or silently move existing WAL directories here. }
  if (ARoot <> '') and (ARoot <> FRoot) then
    raise ESessionError.Create('session root mismatch: ' + FId);
end;

function TSessionOwner.GetIsBusy: Boolean;
begin
  FOperationMu.Acquire;
  try Result := FActive; finally FOperationMu.Release; end;
end;

function TSessionOwner.TryBeginOperation(
  out AOperation: IServerSessionOperation): Boolean;
var Ref: IServerSessionOwner;
begin
  AOperation := nil;
  Result := False;
  FOperationMu.Acquire;
  try
    if FActive then Exit;
    if not FContext.StartWork then Exit;
    FActive := True;
    FExecuting := False;
    FCancelRequested := False;
    Inc(FToken);
    try
      Ref := Self;
      AOperation := TSessionOperation.Create(Self, Ref, FToken);
      Result := True;
    except
      FActive := False;
      FContext.EndWork;
      raise;
    end;
  finally FOperationMu.Release; end;
end;

function TSessionOwner.TryAttachOperation(const AOperationId: string;
  const AAttachment: IServerOperationAttachment): Boolean;
var
  N: Integer;
begin
  Result := False;
  if (AOperationId = '') or (AAttachment = nil) then Exit;
  FOperationMu.Acquire;
  try
    { 条目存在⇔已接受未 Resolve（Admit 登记、Resolve/EndOperation 摘除）。
      与 TryBegin/End 同锁⇒附着对完成原子：要么挂上在飞条目，要么条目已
      摘（done 已在日志，调用方扫日志精确重放）。 }
    if FAdmittedId = AOperationId then
    begin
      N := Length(FAdmittedAttachments);
      SetLength(FAdmittedAttachments, N + 1);
      FAdmittedAttachments[N] := AAttachment;
      Result := True;
    end;
  finally FOperationMu.Release; end;
end;

procedure TSessionOwner.AdmitOperation(const AOperationId: string;
  AToken: Int64);
begin
  if AOperationId = '' then Exit;
  FOperationMu.Acquire;
  try
    FAdmittedId := AOperationId;
    FAdmittedToken := AToken;
    FAdmittedAttachments := nil;
  finally FOperationMu.Release; end;
end;

procedure TSessionOwner.ResolveAdmittedOperation(const AOperationId: string;
  AOk: Boolean; const AResponseJson: string; ACode: Integer;
  const AMessage: string);
var
  Attachments: array of IServerOperationAttachment;
  I: Integer;
begin
  if AOperationId = '' then Exit;
  Attachments := nil;
  FOperationMu.Acquire;
  try
    if FAdmittedId <> AOperationId then Exit;
    Attachments := FAdmittedAttachments;
    FAdmittedAttachments := nil;
    FAdmittedId := '';
    FAdmittedToken := 0;
  finally FOperationMu.Release; end;
  { 锁外触发：notify 回投连接出站（各持其锁），持 FOperationMu 触发会成
    锁序环；单附件异常吞掉保其余（与 best-effort 日志同哲学）。 }
  for I := 0 to High(Attachments) do
    try
      if AOk then
        Attachments[I].NotifyDone(AResponseJson)
      else
        Attachments[I].NotifyError(ACode, AMessage);
    except on E: TObject do ; end;
  Attachments := nil;
end;

{ MC1.4 K3：turn 代际高水位——仅 turn 真接受点调用（agent 两执行路共享锚）。
  单调不回退（防御乱序调用）；与裸 FToken 分家：state/bind/cancel 等操作
  推 FToken 不推此值，审批 decide 代际校验以此为准。 }
procedure TSessionOwner.NoteTurnGeneration(AToken: Int64);
begin
  FOperationMu.Acquire;
  try
    if AToken > FTurnGeneration then
      FTurnGeneration := AToken;
  finally FOperationMu.Release; end;
end;

function TSessionOwner.GetTurnGeneration: Int64;
begin
  FOperationMu.Acquire;
  try Result := FTurnGeneration; finally FOperationMu.Release; end;
end;

procedure TSessionOwner.EndOperation(AToken: Int64);
var
  Attachments: array of IServerOperationAttachment;
  I: Integer;
begin
  Attachments := nil;
  FOperationMu.Acquire;
  try
    if FActive and (FToken = AToken) then
    begin
      FActive := False;
      FContext.EndWork;
      { MC1.4 K2b 安全网：租约归还而 admitted 条目未 Resolve（意外路径）→
        附件补内部错误终态（-32603），不永挂。正常路 Resolve 先于租约归还，
        此处条目已空、零开销。 }
      if (FAdmittedId <> '') and (FAdmittedToken = AToken) then
      begin
        Attachments := FAdmittedAttachments;
        FAdmittedAttachments := nil;
        FAdmittedId := '';
        FAdmittedToken := 0;
      end;
    end;
  finally FOperationMu.Release; end;
  for I := 0 to High(Attachments) do
    try
      Attachments[I].NotifyError(-32603, 'turn ended without terminal');
    except on E: TObject do ; end;
  Attachments := nil;
end;

procedure TSessionOwner.BeginExecution(AToken: Int64);
begin
  FOperationMu.Acquire;
  try
    if (not FActive) or (FToken <> AToken) then
      raise ESessionError.Create('session operation is no longer active');
    FExecuting := True;
  finally FOperationMu.Release; end;
end;

function TSessionOwner.CancelRequested(AToken: Int64): Boolean;
begin
  FOperationMu.Acquire;
  try Result := FActive and (FToken = AToken) and FCancelRequested;
  finally FOperationMu.Release; end;
end;

procedure TSessionOwner.RequestCancel(AToken: Int64);
var Pin: ILockGuard; P: IServerSessionPayload;
begin
  FOperationMu.Acquire;
  try
    if (not FActive) or (FToken <> AToken) then Exit;
    FCancelRequested := True;
  finally FOperationMu.Release; end;
  Pin := PinRead;
  P := GetPayload;
  P.Runtime.RequestCancel;
end;

procedure TSessionOwner.ReplacePayload(const APayload: IServerSessionPayload;
  const AOperation: IServerSessionOperation);
var Guard: ILockGuard; Old: IServerSessionPayload; Ref: IServerSessionOwner;
begin
  Ref := Self;
  if (AOperation = nil) or (AOperation.Owner <> Ref) then
    raise ESessionError.Create('session reload requires its operation lease');
  if (APayload = nil) or (APayload.Session.Id <> FId) or
    (APayload.Session.Root <> FRoot) then
    raise ESessionError.Create('session reload identity mismatch');
  Guard := FDataLock.WriteLock;
  FOperationMu.Acquire;
  try
    if (not FActive) or (FToken <> AOperation.Token) or FExecuting then
      raise ESessionError.Create('session reload is forbidden after execution begins');
    FPayloadMu.Acquire;
    try
      Old := FPayload;
      FPayload := APayload;
    finally FPayloadMu.Release; end;
  finally FOperationMu.Release; end;
  Guard := nil;
  Old := nil;  { runtime/session teardown never runs under payload locks }
end;

constructor TSessionOperation.Create(AOwner: TSessionOwner;
  const ARef: IServerSessionOwner; AToken: Int64);
begin
  inherited Create;
  FOwner := AOwner;
  FOwnerRef := ARef;
  FToken := AToken;
end;

destructor TSessionOperation.Destroy;
begin
  FExecutionPayload := nil;
  FOwner.EndOperation(FToken);
  inherited Destroy;
end;

function TSessionOperation.GetOwner: IServerSessionOwner;
begin Result := FOwnerRef; end;
function TSessionOperation.GetToken: Int64;
begin Result := FToken; end;
function TSessionOperation.GetCancelTarget: IGateCancelTarget;
begin Result := Self; end;
function TSessionOperation.GetCancelRequested: Boolean;
begin Result := FOwner.CancelRequested(FToken); end;
procedure TSessionOperation.LockForExecution;
begin
  { Operation exclusivity protects the generation; native lock guards must
    never travel with a reference released on an arbitrary cancel/pool thread. }
  FOwner.BeginExecution(FToken);
  if FExecutionPayload = nil then FExecutionPayload := FOwner.GetPayload;
end;
procedure TSessionOperation.RequestCancel;
begin FOwner.RequestCancel(FToken); end;

constructor TSessionRegistry.Create(const AHome: string;
  const AOptions: TServerSessionOptions; ARoute: TServerSessionEventRoute;
  AMaxOwners: Integer);
begin
  inherited Create;
  if AMaxOwners < 1 then raise ESessionError.Create('invalid session owner limit');
  FHome := AHome;
  FMaxOwners := AMaxOwners;
  FMu := Mutex;
  FContext := TSessionContext.Create(AOptions, ARoute);
  FContextRef := FContext;
end;

destructor TSessionRegistry.Destroy;
begin
  if FContext <> nil then
  begin
    FContext.Close;
    SetLength(FItems, 0);
    FContext.DisableEvents;
  end;
  inherited Destroy;
end;

function TSessionRegistry.FindLocked(const AId: string): Integer;
var I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Id = AId then Exit(I);
  Result := -1;
end;

function TSessionRegistry.GetHome: string;
begin Result := FHome; end;
function TSessionRegistry.GetOptions: TServerSessionOptions;
begin Result := FContext.Options; end;
function TSessionRegistry.GetCount: Integer;
begin
  FMu.Acquire;
  try Result := Length(FItems); finally FMu.Release; end;
end;
function TSessionRegistry.GetEventFailures: Int64;
begin Result := FContext.EventFailures; end;

function TSessionRegistry.AdoptPayload(var ASession: TSession;
  var ARuntime: TRuntime; var AHooks: THookRegistry): IServerSessionPayload;
begin
  if (ASession = nil) or (ARuntime = nil) or (AHooks = nil) then
    raise ESessionError.Create('incomplete session payload');
  Result := TSessionPayload.Create(FContext, FContextRef,
    ASession, ARuntime, AHooks);
  ASession := nil;
  ARuntime := nil;
  AHooks := nil;
end;

function TSessionRegistry.AcquireExisting(const AId: string): IServerSessionOwner;
var I: Integer; Instance: TSessionOwner;
begin
  Result := nil;
  Instance := nil;
  FMu.Acquire;
  try
    I := FindLocked(AId);
    if I >= 0 then
    begin
      Result := FItems[I].Owner;
      Instance := FItems[I].Instance;
    end;
  finally FMu.Release; end;
  if Instance <> nil then Instance.AwaitReady;
end;

function TSessionRegistry.AcquireOrCreate(const AId, ARoot: string;
  const ABuilder: TServerSessionBuilder): IServerSessionOwner;
var
  I, J: Integer;
  Instance: TSessionOwner;
  Creator: Boolean;
  P: IServerSessionPayload;
begin
  Result := nil;
  Creator := False;
  FMu.Acquire;
  try
    I := FindLocked(AId);
    if I >= 0 then
    begin
      Result := FItems[I].Owner;
      Instance := FItems[I].Instance;
    end
    else
    begin
      if Length(FItems) >= FMaxOwners then Exit;
      if not FContext.StartWork then
        raise ESessionError.Create('session registry is shutting down');
      try
        Instance := TSessionOwner.Create(AId, ARoot, FContext, FContextRef);
        Result := Instance;
        I := Length(FItems);
        SetLength(FItems, I + 1);
        FItems[I].Id := AId;
        FItems[I].Owner := Result;
        FItems[I].Instance := Instance;
        Creator := True;
      except
        FContext.EndWork;
        raise;
      end;
    end;
  finally FMu.Release; end;
  Result.AssertRoot(ARoot);
  if not Creator then
  begin
    Instance.AwaitReady;
    Exit;
  end;
  try
    try
      if not Assigned(ABuilder) then
        raise ESessionError.Create('session builder is required');
      P := ABuilder();
      Instance.Complete(P);
    except
      on E: TObject do
      begin
        Instance.Fail(CurrentExceptionMessage);
        FMu.Acquire;
        try
          I := FindLocked(AId);
          if (I >= 0) and (FItems[I].Owner = Result) then
          begin
            for J := I to High(FItems) - 1 do FItems[J] := FItems[J + 1];
            SetLength(FItems, Length(FItems) - 1);
          end;
        finally FMu.Release; end;
        raise;
      end;
    end;
  finally FContext.EndWork; end;
end;

function TSessionRegistry.SnapshotOwners: TServerSessionOwners;
var I, N: Integer;
begin
  Result := nil;
  FMu.Acquire;
  try
    SetLength(Result, Length(FItems));
    N := 0;
    for I := 0 to High(FItems) do
      if FItems[I].Instance.IsReady then
      begin
        Result[N] := FItems[I].Owner;
        Inc(N);
      end;
    SetLength(Result, N);
  finally FMu.Release; end;
end;

procedure TSessionRegistry.SetEventHub(AHub: TEventHub);
begin FContext.AttachHub(AHub); end;
procedure TSessionRegistry.BeginShutdown;
begin FContext.Close; end;
function TSessionRegistry.WaitQuiescent(ATimeoutNs: Int64): Boolean;
begin Result := FContext.FIdle.WaitTimeout(ATimeoutNs); end;

function NewServerSessionRegistry(const AHome: string;
  const AOptions: TServerSessionOptions; ARoute: TServerSessionEventRoute;
  AMaxOwners: Integer): IServerSessionRegistry;
begin
  Result := TSessionRegistry.Create(AHome, AOptions, ARoute, AMaxOwners);
end;

end.
