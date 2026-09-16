unit code888.runtime.ops;
{**
 * runtime ops 桥（HostOps 薄组合单源，显式引用零拷贝）。
 * 反 Hub 聚合：可变单源 TOpsShared + 三窄桥（Subagent/Turn/Request 各实现一 Ops），
 * 簇侧直接持有三窄桥（单跳）；TRuntimeOpsBridge 仅为兼容垫片（持三窄桥二次委托，
 * 下版删除，新代码一律直取三窄面）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.runtime.env,
  code888.runtime.budget,
  code888.runtime.retry,
  code888.runtime.state,
  code888.runtime.request,
  code888.runtime.subagent,
  code888.runtime.hosts;

type
  TOpsStreamCallback = procedure(const ADelta: TStreamDelta);

  { 可变组合单源（Create 期装配引用，调用期解引；对象引用零拷贝，不拥有协作件） }
  TOpsShared = class
  private
    FSession: TSession;
    FProvider: TLLMProvider;
    FTools: TToolSpecArray;
    FEnv: TRuntimeEnv;
    FState: TRuntimeState;
    FBudget: TRuntimeBudget;
    FRetry: TRuntimeRetry;
    FRequest: TRequestRunner;
    FApproval: TApprovalStore;
    FConfirm: TConfirmCallback;
    FObserver: TOpsStreamCallback;
    FRestart: TRuntimeRestartCallback;
    FCompactionPrompt: string;
    FCompactionProvider: TLLMProvider;
  public
    constructor Create(AEnv: TRuntimeEnv; AState: TRuntimeState;
      ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
      ARequest: TRequestRunner; const ACompactionPrompt: string);
    procedure BindSession(ASession: TSession);
    procedure BindRequest(ARequest: TRequestRunner);
    procedure SetProvider(const AProvider: TLLMProvider);
    { Wave 3 刀 9：摘要专用提供方（nil=主提供方；刀 12 路由填充） }
    procedure SetCompactionProvider(const AProvider: TLLMProvider);
    procedure SetTools(const ATools: array of TToolSpec);
    function GetToolsCopy: TToolSpecArray;
    procedure SetApproval(const AStore: TApprovalStore);
    function GetApproval: TApprovalStore;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    procedure SetConfirm(ACallback: TConfirmCallback);
    procedure SetObserver(ACallback: TOpsStreamCallback);
    procedure SetRestart(ACallback: TRuntimeRestartCallback);
    property Session: TSession read FSession write FSession;
    property Provider: TLLMProvider read FProvider write FProvider;
    property Env: TRuntimeEnv read FEnv;
    property State: TRuntimeState read FState;
    property Budget: TRuntimeBudget read FBudget;
    property Retry: TRuntimeRetry read FRetry;
    property Request: TRequestRunner read FRequest write FRequest;
    property Confirm: TConfirmCallback read FConfirm write FConfirm;
    property Observer: TOpsStreamCallback read FObserver write FObserver;
    property Restart: TRuntimeRestartCallback read FRestart write FRestart;
    property CompactionPrompt: string read FCompactionPrompt;
    property CompactionProvider: TLLMProvider read FCompactionProvider
      write FCompactionProvider;
  end;

  { 子代理窄桥：仅 Subagent 切片（会话/提供方/工具一览/上下文/审批/重启） }
  TSubagentOpsPart = class(TInterfacedObject, ISubagentOps)
  private
    FShared: TOpsShared;
  public
    constructor Create(AShared: TOpsShared);
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Drain(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array);
    function GetTools: TToolSpecArray;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function GetRestart: TRuntimeRestartCallback;
    function NowStr: string;
  end;

  { Turn 窄桥：仅 Turn 切片（会话/工具一览/审批/上下文/收尾/doom/请求/状态） }
  TTurnOpsPart = class(TInterfacedObject, ITurnOps)
  private
    FShared: TOpsShared;
  public
    constructor Create(AShared: TOpsShared);
    function GetSession: TSession;
    function GetTools: TToolSpecArray;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function FinishText(const AReason: string): Boolean;
    function DoomAsk(const ACalls: TToolCallArray): Boolean;
    function RequestFold(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    function NowStr: string;
    procedure SetStateByOrd(AState: Integer);
  end;

  { 请求窄桥：仅 Request 切片（会话/提供方/观察/重启/压缩预算/失败） }
  TRequestOpsPart = class(TInterfacedObject, IRequestOps)
  private
    FShared: TOpsShared;
  public
    constructor Create(AShared: TOpsShared);
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Observe(const ADelta: TStreamDelta);
    procedure Notify;
    function GetCompBudget: Integer;
    procedure DecCompBudget;
    function DoCompaction: Boolean;
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure DoFail;
  end;

  { Ops 组合门面（兼容垫片，下版删除）：持三窄桥二次委托零业务逻辑；
    新代码直取 SubagentOps/TurnOps/RequestOps 三窄面（见 TRuntimeCluster
    FCOpsSub/FCOpsTurn/FCOpsReq），不再经此桥中转 }
  TRuntimeOpsBridge = class(TInterfacedObject,
    ISubagentOps, ITurnOps, IRequestOps)
  private
    FShared: TOpsShared;
    FSub: ISubagentOps;
    FTurn: ITurnOps;
    FReq: IRequestOps;
  public
    constructor Create(AEnv: TRuntimeEnv; AState: TRuntimeState;
      ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
      ARequest: TRequestRunner; const ACompactionPrompt: string);
    destructor Destroy; override;
    procedure BindSession(ASession: TSession);
    procedure BindRequest(ARequest: TRequestRunner);
    procedure SetProvider(const AProvider: TLLMProvider);
    procedure SetCompactionProvider(const AProvider: TLLMProvider);
    procedure SetTools(const ATools: array of TToolSpec);
    procedure SetApproval(const AStore: TApprovalStore);
    function GetApproval: TApprovalStore;
    procedure SetConfirm(ACallback: TConfirmCallback);
    procedure SetObserver(ACallback: TOpsStreamCallback);
    procedure SetRestart(ACallback: TRuntimeRestartCallback);
    { 单跳出口：直取三窄桥（簇侧持有，新代码路径；桥实现仅二次委托） }
    function SubagentPart: ISubagentOps;
    function TurnPart: ITurnOps;
    function RequestPart: IRequestOps;
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Drain(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array);
    function GetTools: TToolSpecArray;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function GetRestart: TRuntimeRestartCallback;
    function NowStr: string;
    function FinishText(const AReason: string): Boolean;
    function DoomAsk(const ACalls: TToolCallArray): Boolean;
    function RequestFold(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    procedure SetStateByOrd(AState: Integer);
    procedure Observe(const ADelta: TStreamDelta);
    procedure Notify;
    function GetCompBudget: Integer;
    procedure DecCompBudget;
    function DoCompaction: Boolean;
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure DoFail;
  end;

implementation

uses
  code888.runtime.compact;

{ compact 依赖快照（调用期由单源组装；记录赋值零拷贝引用） }
function OpsCompactDeps(const S: TOpsShared): TCompactDeps;
begin
  Result.Session := S.Session;
  Result.Provider := S.Provider;
  Result.Budget := S.Budget;
  Result.State := S.State;
  Result.Retry := S.Retry;
  Result.Env := S.Env;
  Result.Request := S.Request;
  Result.Knobs := S.Budget.CompactionKnobs;
  Result.CompactProvider := S.CompactionProvider;
end;

{ 上下文注入共享 helper（Subagent/Turn 两窄桥复用；无堆分配） }
procedure OpsInjectCtx(const S: TOpsShared);
var
  LCancel: ICancellationToken;
  LEnv: TRuntimeEnv;
  LState: TRuntimeState;
begin
  if S = nil then
    Exit;
  LEnv := S.Env;
  LState := S.State;
  if LEnv = nil then
    Exit;
  LCancel := nil;
  if (LState <> nil) and (LState.TurnCancel <> nil) and
    (LState.TurnCancel.Token <> nil) then
    LCancel := LState.TurnCancel.Token;
  LEnv.InjectToolContextPerTool(LCancel);
end;

constructor TOpsShared.Create(AEnv: TRuntimeEnv; AState: TRuntimeState;
  ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  ARequest: TRequestRunner; const ACompactionPrompt: string);
begin
  inherited Create;
  FEnv := AEnv;
  FState := AState;
  FBudget := ABudget;
  FRetry := ARetry;
  FRequest := ARequest;
  FCompactionPrompt := ACompactionPrompt;
  FApproval := EmptyApprovalStore;
end;

procedure TOpsShared.BindSession(ASession: TSession);
begin
  FSession := ASession;
end;

procedure TOpsShared.BindRequest(ARequest: TRequestRunner);
begin
  FRequest := ARequest;
end;

procedure TOpsShared.SetProvider(const AProvider: TLLMProvider);
begin
  FProvider := AProvider;
end;

procedure TOpsShared.SetCompactionProvider(const AProvider: TLLMProvider);
begin
  FCompactionProvider := AProvider;
end;

procedure TOpsShared.SetTools(const ATools: array of TToolSpec);
var
  I: Integer;
begin
  SetLength(FTools, Length(ATools));
  for I := 0 to High(ATools) do
    FTools[I] := ATools[I];
end;

function TOpsShared.GetToolsCopy: TToolSpecArray;
begin
  Result := Copy(FTools, 0, Length(FTools));
end;

procedure TOpsShared.SetApproval(const AStore: TApprovalStore);
begin
  FApproval := AStore;
end;

function TOpsShared.GetApproval: TApprovalStore;
begin
  Result := FApproval;
end;

function TOpsShared.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  Result := ApprovalStoreHas(FApproval, AKey, AApproved);
end;

procedure TOpsShared.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  ApprovalStorePut(FApproval, AKey, AApproved);
end;

procedure TOpsShared.SetConfirm(ACallback: TConfirmCallback);
begin
  FConfirm := ACallback;
end;

procedure TOpsShared.SetObserver(ACallback: TOpsStreamCallback);
begin
  FObserver := ACallback;
end;

procedure TOpsShared.SetRestart(ACallback: TRuntimeRestartCallback);
begin
  FRestart := ACallback;
end;

constructor TSubagentOpsPart.Create(AShared: TOpsShared);
begin
  inherited Create;
  FShared := AShared;
end;

constructor TTurnOpsPart.Create(AShared: TOpsShared);
begin
  inherited Create;
  FShared := AShared;
end;

constructor TRequestOpsPart.Create(AShared: TOpsShared);
begin
  inherited Create;
  FShared := AShared;
end;

constructor TRuntimeOpsBridge.Create(AEnv: TRuntimeEnv; AState: TRuntimeState;
  ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
  ARequest: TRequestRunner; const ACompactionPrompt: string);
begin
  inherited Create;
  FShared := TOpsShared.Create(AEnv, AState, ABudget, ARetry,
    ARequest, ACompactionPrompt);
  try
    FSub := TSubagentOpsPart.Create(FShared);
    FTurn := TTurnOpsPart.Create(FShared);
    FReq := TRequestOpsPart.Create(FShared);
  except
    FSub := nil;
    FTurn := nil;
    FReq := nil;
    FShared.Free;
    FShared := nil;
    raise;
  end;
end;

destructor TRuntimeOpsBridge.Destroy;
begin
  FSub := nil;
  FTurn := nil;
  FReq := nil;
  if FShared <> nil then
  begin
    FShared.Free;
    FShared := nil;
  end;
  inherited Destroy;
end;

function TRuntimeOpsBridge.SubagentPart: ISubagentOps;
begin
  Result := FSub;
end;

function TRuntimeOpsBridge.TurnPart: ITurnOps;
begin
  Result := FTurn;
end;

function TRuntimeOpsBridge.RequestPart: IRequestOps;
begin
  Result := FReq;
end;

procedure TRuntimeOpsBridge.BindSession(ASession: TSession);
begin
  if FShared <> nil then
    FShared.BindSession(ASession);
end;

procedure TRuntimeOpsBridge.BindRequest(ARequest: TRequestRunner);
begin
  if FShared <> nil then
    FShared.BindRequest(ARequest);
end;

procedure TRuntimeOpsBridge.SetProvider(const AProvider: TLLMProvider);
begin
  if FShared <> nil then
    FShared.SetProvider(AProvider);
end;

procedure TRuntimeOpsBridge.SetCompactionProvider(
  const AProvider: TLLMProvider);
begin
  if FShared <> nil then
    FShared.SetCompactionProvider(AProvider);
end;

procedure TRuntimeOpsBridge.SetTools(const ATools: array of TToolSpec);
begin
  if FShared <> nil then
    FShared.SetTools(ATools);
end;

procedure TRuntimeOpsBridge.SetApproval(const AStore: TApprovalStore);
begin
  if FShared <> nil then
    FShared.SetApproval(AStore);
end;

function TRuntimeOpsBridge.GetApproval: TApprovalStore;
begin
  Result := EmptyApprovalStore;
  if FShared = nil then
    Exit;
  Result := FShared.GetApproval;
end;

procedure TRuntimeOpsBridge.SetConfirm(ACallback: TConfirmCallback);
begin
  if FShared <> nil then
    FShared.SetConfirm(ACallback);
end;

procedure TRuntimeOpsBridge.SetObserver(ACallback: TOpsStreamCallback);
begin
  if FShared <> nil then
    FShared.SetObserver(ACallback);
end;

procedure TRuntimeOpsBridge.SetRestart(ACallback: TRuntimeRestartCallback);
begin
  if FShared <> nil then
    FShared.SetRestart(ACallback);
end;

function TSubagentOpsPart.GetSession: TSession;
begin
  Result := nil;
  if FShared <> nil then
    Result := FShared.Session;
end;

function TSubagentOpsPart.GetProvider: TLLMProvider;
begin
  Result := nil;
  if FShared <> nil then
    Result := FShared.Provider;
end;

procedure TSubagentOpsPart.Drain(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array);
begin
  ADeltas := nil;
  AThinkMs := nil;
  if (FShared = nil) or (FShared.Request = nil) then
    Exit;
  FShared.Request.DrainCompletionObserved(AComp, ADeltas, AThinkMs, True);
end;

function TSubagentOpsPart.GetTools: TToolSpecArray;
begin
  Result := nil;
  if FShared = nil then
    Exit;
  Result := FShared.GetToolsCopy;
end;

procedure TSubagentOpsPart.InjectCtx;
begin
  OpsInjectCtx(FShared);
end;

function TSubagentOpsPart.AcquireCtx: TToolContext;
begin
  Result := Default(TToolContext);
  if (FShared <> nil) and (FShared.Env <> nil) then
    Result := FShared.Env.GetToolCtx;
end;

function TSubagentOpsPart.HasConfirm: Boolean;
begin
  Result := (FShared <> nil) and Assigned(FShared.Confirm);
end;

function TTurnOpsPart.GetSession: TSession;
begin
  Result := nil;
  if FShared <> nil then
    Result := FShared.Session;
end;

function TTurnOpsPart.GetTools: TToolSpecArray;
begin
  Result := nil;
  if FShared = nil then
    Exit;
  Result := FShared.GetToolsCopy;
end;

procedure TTurnOpsPart.InjectCtx;
begin
  OpsInjectCtx(FShared);
end;

function TTurnOpsPart.AcquireCtx: TToolContext;
begin
  Result := Default(TToolContext);
  if (FShared <> nil) and (FShared.Env <> nil) then
    Result := FShared.Env.GetToolCtx;
end;

function TTurnOpsPart.HasConfirm: Boolean;
begin
  Result := (FShared <> nil) and Assigned(FShared.Confirm);
end;

function TRuntimeOpsBridge.GetSession: TSession;
begin
  Result := nil;
  if FSub <> nil then
    Result := FSub.GetSession;
end;

function TRuntimeOpsBridge.GetProvider: TLLMProvider;
begin
  Result := nil;
  if FSub <> nil then
    Result := FSub.GetProvider;
end;

procedure TRuntimeOpsBridge.Drain(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array);
begin
  ADeltas := nil;
  AThinkMs := nil;
  if FSub = nil then
    Exit;
  FSub.Drain(AComp, ADeltas, AThinkMs);
end;

function TRuntimeOpsBridge.GetTools: TToolSpecArray;
begin
  Result := nil;
  if FSub = nil then
    Exit;
  Result := FSub.GetTools;
end;

procedure TRuntimeOpsBridge.InjectCtx;
begin
  if FSub = nil then
    Exit;
  FSub.InjectCtx;
end;

function TRuntimeOpsBridge.AcquireCtx: TToolContext;
begin
  Result := Default(TToolContext);
  if FSub = nil then
    Exit;
  Result := FSub.AcquireCtx;
end;

function TRuntimeOpsBridge.HasConfirm: Boolean;
begin
  Result := (FSub <> nil) and FSub.HasConfirm;
end;

function TSubagentOpsPart.AskConfirm(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  if (FShared = nil) or (not Assigned(FShared.Confirm)) then
    Exit(False);
  Result := FShared.Confirm(AName, AReason, AApproved, AFeedback);
end;

function TSubagentOpsPart.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  if FShared = nil then
    Exit(False);
  Result := FShared.ApprovalHas(AKey, AApproved);
end;

procedure TSubagentOpsPart.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  if FShared = nil then
    Exit;
  FShared.ApprovalPut(AKey, AApproved);
end;

function TSubagentOpsPart.GetRestart: TRuntimeRestartCallback;
begin
  Result := nil;
  if FShared <> nil then
    Result := FShared.Restart;
end;

function TSubagentOpsPart.NowStr: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TTurnOpsPart.AskConfirm(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  if (FShared = nil) or (not Assigned(FShared.Confirm)) then
    Exit(False);
  Result := FShared.Confirm(AName, AReason, AApproved, AFeedback);
end;

function TTurnOpsPart.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  if FShared = nil then
    Exit(False);
  Result := FShared.ApprovalHas(AKey, AApproved);
end;

procedure TTurnOpsPart.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  if FShared = nil then
    Exit;
  FShared.ApprovalPut(AKey, AApproved);
end;

function TTurnOpsPart.NowStr: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TRuntimeOpsBridge.AskConfirm(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  if FSub = nil then
    Exit(False);
  Result := FSub.AskConfirm(AName, AReason, AApproved, AFeedback);
end;

function TRuntimeOpsBridge.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  if FSub = nil then
    Exit(False);
  Result := FSub.ApprovalHas(AKey, AApproved);
end;

procedure TRuntimeOpsBridge.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  if FSub = nil then
    Exit;
  FSub.ApprovalPut(AKey, AApproved);
end;

function TRuntimeOpsBridge.GetRestart: TRuntimeRestartCallback;
begin
  Result := nil;
  if FSub = nil then
    Exit;
  Result := FSub.GetRestart;
end;

function TRuntimeOpsBridge.NowStr: string;
begin
  if FSub <> nil then
  begin
    Result := FSub.NowStr;
    Exit;
  end;
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TTurnOpsPart.FinishText(const AReason: string): Boolean;
begin
  if FShared = nil then
    Exit(False);
  Result := CompactFinishWithText(OpsCompactDeps(FShared), AReason);
end;

function TTurnOpsPart.DoomAsk(const ACalls: TToolCallArray): Boolean;
begin
  if FShared = nil then
    Exit(False);
  Result := CompactAskIfDoomLoop(OpsCompactDeps(FShared), ACalls, FShared.Confirm);
end;

function TTurnOpsPart.RequestFold(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
begin
  AAsst := Default(TMessage);
  ADeltas := nil;
  AThinkMs := nil;
  if (FShared = nil) or (FShared.Request = nil) then
    Exit(False);
  Result := FShared.Request.RequestAndFoldResilient(AMsgs, ATools, AAsst, ADeltas, AThinkMs);
end;

procedure TTurnOpsPart.SetStateByOrd(AState: Integer);
begin
  if FShared = nil then
    Exit;
  if (AState < Ord(Low(TStateEnum))) or (AState > Ord(High(TStateEnum))) then
    Exit;
  if (FShared.Retry <> nil) and (AState in [0, 8, 9]) and
    (FShared.Retry.Note <> '') then
    FShared.Retry.ClearNote;
  if FShared.State <> nil then
    FShared.State.SetState(TStateEnum(AState));
end;

function TRequestOpsPart.GetSession: TSession;
begin
  Result := nil;
  if FShared <> nil then
    Result := FShared.Session;
end;

function TRequestOpsPart.GetProvider: TLLMProvider;
begin
  Result := nil;
  if FShared <> nil then
    Result := FShared.Provider;
end;

procedure TRequestOpsPart.Observe(const ADelta: TStreamDelta);
begin
  if (FShared = nil) or (not Assigned(FShared.Observer)) then
    Exit;
  FShared.Observer(ADelta);
end;

procedure TRequestOpsPart.Notify;
begin
  if (FShared = nil) or (not Assigned(FShared.Restart)) then
    Exit;
  FShared.Restart();
end;

function TRequestOpsPart.GetCompBudget: Integer;
begin
  Result := 0;
  if (FShared = nil) or (FShared.Budget = nil) then
    Exit;
  Result := FShared.Budget.CompactionBudget;
end;

procedure TRequestOpsPart.DecCompBudget;
begin
  if (FShared = nil) or (FShared.Budget = nil) then
    Exit;
  FShared.Budget.DecCompactionBudget;
end;

function TRequestOpsPart.DoCompaction: Boolean;
begin
  if FShared = nil then
    Exit(False);
  Result := CompactSucceed(OpsCompactDeps(FShared), FShared.CompactionPrompt);
end;

function TRequestOpsPart.CompactionAutoDue(
  const AMsgs: array of TMessage): Boolean;
var
  K: TCompactKnobs;
begin
  Result := False;
  if (FShared = nil) or (FShared.Budget = nil) then
    Exit;
  K := FShared.Budget.CompactionKnobs;
  Result := K.AutoCompact and (K.TokenBudget > 0) and
    (EstimateMessageTokens(AMsgs) > K.TokenBudget);
end;

function TRequestOpsPart.CompactionSucceedAuto: Boolean;
var
  D: TCompactDeps;
  Dec: string;
begin
  Result := False;
  if FShared = nil then
    Exit;
  D := OpsCompactDeps(FShared);
  Result := CompactBudgeted(D, D.Knobs, FShared.CompactionPrompt, 'auto',
    Dec);
end;

procedure TRequestOpsPart.DoFail;
begin
  if (FShared = nil) or (FShared.State = nil) then
    Exit;
  FShared.State.SetState(seFailed);
end;

function TRuntimeOpsBridge.FinishText(const AReason: string): Boolean;
begin
  if FTurn = nil then
    Exit(False);
  Result := FTurn.FinishText(AReason);
end;

function TRuntimeOpsBridge.DoomAsk(const ACalls: TToolCallArray): Boolean;
begin
  if FTurn = nil then
    Exit(False);
  Result := FTurn.DoomAsk(ACalls);
end;

function TRuntimeOpsBridge.RequestFold(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
begin
  AAsst := Default(TMessage);
  ADeltas := nil;
  AThinkMs := nil;
  if FTurn = nil then
    Exit(False);
  Result := FTurn.RequestFold(AMsgs, ATools, AAsst, ADeltas, AThinkMs);
end;

procedure TRuntimeOpsBridge.SetStateByOrd(AState: Integer);
begin
  if FTurn = nil then
    Exit;
  FTurn.SetStateByOrd(AState);
end;

procedure TRuntimeOpsBridge.Observe(const ADelta: TStreamDelta);
begin
  if FReq = nil then
    Exit;
  FReq.Observe(ADelta);
end;

procedure TRuntimeOpsBridge.Notify;
begin
  if FReq = nil then
    Exit;
  FReq.Notify;
end;

function TRuntimeOpsBridge.GetCompBudget: Integer;
begin
  Result := 0;
  if FReq = nil then
    Exit;
  Result := FReq.GetCompBudget;
end;

procedure TRuntimeOpsBridge.DecCompBudget;
begin
  if FReq = nil then
    Exit;
  FReq.DecCompBudget;
end;

function TRuntimeOpsBridge.DoCompaction: Boolean;
begin
  if FReq = nil then
    Exit(False);
  Result := FReq.DoCompaction;
end;

function TRuntimeOpsBridge.CompactionAutoDue(
  const AMsgs: array of TMessage): Boolean;
begin
  if FReq = nil then
    Exit(False);
  Result := FReq.CompactionAutoDue(AMsgs);
end;

function TRuntimeOpsBridge.CompactionSucceedAuto: Boolean;
begin
  if FReq = nil then
    Exit(False);
  Result := FReq.CompactionSucceedAuto;
end;

procedure TRuntimeOpsBridge.DoFail;
begin
  if FReq = nil then
    Exit;
  FReq.DoFail;
end;

end.
