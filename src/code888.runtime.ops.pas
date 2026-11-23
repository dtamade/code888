unit code888.runtime.ops;
{**
 * runtime ops 桥（HostOps 薄组合单源，显式引用零拷贝）。
 * 反 Hub 聚合：可变单源 TOpsShared + 三窄桥（Subagent/Turn/Request 各实现一 Ops），
 * 簇侧直接持有共享体与三窄桥（单跳）；K5.1 兼容垫片已删除。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.thread.intf,
  nextpas.core.sync,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.context.prompt,
  code888.runtime.env,
  code888.runtime.budget,
  code888.runtime.retry,
  code888.runtime.state,
  code888.runtime.activity,
  code888.runtime.request,
  code888.runtime.subagent,
  code888.runtime.hosts,
  code888.tools.mcp.store,
  code888.tools.mcp.runtime;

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
    { R-B43：审批表互斥（turn 线程 ApprovalPutAlways/ApprovalHas 与 TUI 侧
      Get/Set/Mirror 并发；此前无锁，理论上可撕裂 Entry 数组。所有读写
      一律经本锁，公开面已持锁，调用方不得再套锁） }
    FMuApproval: INativeMutex;
    FConfirm: TConfirmCallback;
    FObserver: TOpsStreamCallback;
    FRestart: TRuntimeRestartCallback;
    { MC3 活动视图：生成中内容的有界快照 + live 版本；锁只护状态，观察者
      一律锁外派发（不得阻塞 turn）。 }
    FMuActivity: INativeMutex;
    FActivity: TActivityState;
    FActivityObserver: TActivityObserver;
    { MC3：多订阅者（IActivitySink；每连接独立有界队列归订阅方）。 }
    FActivitySinks: array of record
      Id: Int64;
      Sink: IActivitySink;
    end;
    FActivitySinkSeq: Int64;
    FCompactionPrompt: string;
    FCompactionProvider: TLLMProvider;
    { T-21：系统提示/项目指令装配（会话根 + 进程 cwd + 配置键；缓存单源） }
    FContextPrompt: TContextPromptCache;
    FContextSettings: TContextPromptSettings;
    procedure DispatchActivity(const AEvents: TActivityEvents);
    procedure ClearActivityLocked;
  public
    constructor Create(AEnv: TRuntimeEnv; AState: TRuntimeState;
      ABudget: TRuntimeBudget; ARetry: TRuntimeRetry;
      ARequest: TRequestRunner; const ACompactionPrompt: string);
    destructor Destroy; override;
    procedure BindSession(ASession: TSession);
    procedure BindRequest(ARequest: TRequestRunner);
    procedure SetProvider(const AProvider: TLLMProvider);
    { Wave 3 刀 9：摘要专用提供方（nil=主提供方；刀 12 路由填充） }
    procedure SetCompactionProvider(const AProvider: TLLMProvider);
    procedure SetTools(const ATools: array of TToolSpec);
    function GetToolsCopy: TToolSpecArray;
    procedure SetApproval(const AStore: TApprovalStore);
    { R-B44：值拷贝语义——锁外改动再 SetApproval 会覆盖并发写入。
      新代码用 ApprovalPut/ApprovalPutAlways/ApprovalMirrorAlways/
      ApprovalClearAlwaysAt 原子面；本对仅保留给整表替换（装配/测试）。
      $WARNING 若只需读键集，用 ApprovalAlwaysKeys 而非 Get。 }
    function GetApproval: TApprovalStore; deprecated
      'value copy: mutating it outside the lock and calling SetApproval drops concurrent writes; use atomic Approval* methods';
    { R-B44：原子只读键集（always 键，序即表序）。 }
    function ApprovalAlwaysKeys: TApprovalKeyArray;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀直写（Always=True 前缀键；满表 False fail-closed）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    { R-B43/R-B45：原子镜像（读-改-写在同一把锁内；TUI 远端驾驶舱用）。
      避免 GetApproval → 改 → SetApproval 三段的写回覆盖并发 turn 写入。
      返回 False = 满表全回滚（表未改动，调用方须报告镜像失败）。 }
    function ApprovalMirrorAlways(const AKeys: array of string): Boolean;
    { R-B44：原子按序号删（0=全清），返回删除条数（原子；不再 Get→改→Set）。 }
    function ApprovalClearAlwaysAt(AIndex: Integer): Integer;
    function ApprovalClearAlwaysAtEx(AIndex: Integer;
      out AOk: Boolean): Integer;
    { R-B49：原子删除并带回键名（回执文案与实删项一致）。 }
    function ApprovalClearAlwaysAtNamed(AIndex: Integer; out AOk: Boolean;
      out AKey: string): Integer;
    procedure SetConfirm(ACallback: TConfirmCallback);
    procedure SetObserver(ACallback: TOpsStreamCallback);
    procedure SetActivityObserver(ACallback: TActivityObserver);
    { MC3：多订阅者注册/注销（返回订阅 id；接口引用由本表持有）。 }
    function AddActivitySink(const ASink: IActivitySink): Int64;
    procedure RemoveActivitySink(AId: Int64);
    procedure SetRestart(ACallback: TRuntimeRestartCallback);
    { MC3：turn 生命周期 → 活动视图（Begin/Attempt/End 锁内更新、锁外派发）。 }
    procedure ActivityBegin(const ATurnId: string);
    procedure ActivityAttempt(AAttempt: Integer);
    procedure ActivityEnd(ACancelled: Boolean);
    procedure ActivityClear;
    function ActivitySnapshot: TActivitySnapshot;
    { 流 delta 入口（TRequestOpsPart.Observe 调用；无观察者也维护快照）。 }
    procedure ActivityApplyObserved(const ADelta: TStreamDelta);
    { T-21：配置键消费点（cluster.ApplyConfig 调用；值不变不失效缓存） }
    procedure SetContextPrompt(AEnabled: Boolean; AMaxBytes: Int64);
    { 当前会话的系统文本（装配单源；未绑会话/关闭时返回空串 = 零注入） }
    function SystemText: string;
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
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀直写（窄桥自宿主共享面取，不自持存储）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function GetRestart: TRuntimeRestartCallback;
    function NowStr: string;
    function GetSystemText: string;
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
    { F-F：always 前缀键沉淀直写（窄桥自宿主共享面取，不自持存储）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function FinishText(const AReason: string): Boolean;
    function DoomAsk(const ACalls: TToolCallArray): Boolean;
    function RequestFold(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    { K74 异步 turn：取一台 request 簇的「请求→折叠」状态机 }
    function NewRequestMachine(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec): TRequestMachine;
    function NowStr: string;
    procedure SetStateByOrd(AState: Integer);
    procedure ActivityBegin(const ATurnId: string);
    procedure ActivityEnd(ACancelled: Boolean);
    procedure ActivityAttempt(AAttempt: Integer);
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
    procedure ActivityAttempt(AAttempt: Integer);
    procedure DecCompBudget;
    function DoCompaction: Boolean;
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure DoFail;
    function GetSystemText: string;
  end;

{ W2-T6 MCP tick entry (consumes store.PollOnce; nil-store skip). }
procedure OpsMcpTick(AStore: TMcpStore; ANowMs: Int64);

implementation

uses
  nextpas.core.fs,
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
  FMuApproval := Mutex;
  FMuActivity := Mutex;
  FActivity := Default(TActivityState);
  FActivityObserver := nil;
  FActivitySinkSeq := 0;
  FContextPrompt := TContextPromptCache.Create;
  FContextSettings := DefaultContextPromptSettings;
end;

destructor TOpsShared.Destroy;
begin
  FContextPrompt.Free;
  FContextPrompt := nil;
  inherited Destroy;
end;

procedure TOpsShared.BindSession(ASession: TSession);
begin
  { MC3：换绑会话即清空旧活动视图（防跨会话残留/误归属）。 }
  ActivityClear;
  FSession := ASession;
  { 会话根变化 → 指令集合变化；缓存必须失效（不能把上一会话的文本带过去） }
  if FContextPrompt <> nil then
    FContextPrompt.Invalidate;
end;

procedure TOpsShared.SetContextPrompt(AEnabled: Boolean; AMaxBytes: Int64);
begin
  if AMaxBytes < 0 then
    AMaxBytes := 0;
  if AMaxBytes > kContextMaxBytesLimit then
    AMaxBytes := kContextMaxBytesLimit;
  if (FContextSettings.Enabled = AEnabled) and
    (FContextSettings.MaxBytes = AMaxBytes) then
    Exit;
  FContextSettings.Enabled := AEnabled;
  FContextSettings.MaxBytes := AMaxBytes;
  if FContextPrompt <> nil then
    FContextPrompt.Invalidate;
end;

function TOpsShared.SystemText: string;
var
  LAssembly: TContextAssembly;
begin
  Result := '';
  if (FContextPrompt = nil) or (FSession = nil) then
    Exit;
  LAssembly := FContextPrompt.Resolve(FSession.Root, GetCurrentDir,
    FContextSettings);
  Result := LAssembly.Text;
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
  FMuApproval.Acquire;
  try
    FApproval := AStore;
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.GetApproval: TApprovalStore;
begin
  FMuApproval.Acquire;
  try
    Result := FApproval;
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.ApprovalAlwaysKeys: TApprovalKeyArray;
begin
  FMuApproval.Acquire;
  try
    Result := ApprovalStoreAlwaysKeys(FApproval);
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  FMuApproval.Acquire;
  try
    Result := ApprovalStoreHas(FApproval, AKey, AApproved);
  finally
    FMuApproval.Release;
  end;
end;

procedure TOpsShared.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  FMuApproval.Acquire;
  try
    ApprovalStorePut(FApproval, AKey, AApproved);
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.ApprovalMirrorAlways(
  const AKeys: array of string): Boolean;
begin
  FMuApproval.Acquire;
  try
    Result := ApprovalStoreMirrorAlways(FApproval, AKeys);
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.ApprovalClearAlwaysAt(AIndex: Integer): Integer;
begin
  FMuApproval.Acquire;
  try
    Result := ApprovalStoreClearAlwaysAt(FApproval, AIndex);
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.ApprovalClearAlwaysAtEx(AIndex: Integer;
  out AOk: Boolean): Integer;
begin
  FMuApproval.Acquire;
  try
    Result := ApprovalStoreClearAlwaysAtEx(FApproval, AIndex, AOk);
  finally
    FMuApproval.Release;
  end;
end;

function TOpsShared.ApprovalClearAlwaysAtNamed(AIndex: Integer;
  out AOk: Boolean; out AKey: string): Integer;
begin
  FMuApproval.Acquire;
  try
    Result := ApprovalStoreClearAlwaysAtNamed(FApproval, AIndex, AOk, AKey);
  finally
    FMuApproval.Release;
  end;
end;

{ F-F：always 前缀键沉淀直写（调用方 fail-closed，见 ApprovalStorePutAlways）。 }
function TOpsShared.ApprovalPutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  FMuApproval.Acquire;
  try
    Result := ApprovalStorePutAlways(FApproval, AKey, AApproved);
  finally
    FMuApproval.Release;
  end;
end;

procedure TOpsShared.SetConfirm(ACallback: TConfirmCallback);
begin
  FConfirm := ACallback;
end;

procedure TOpsShared.SetObserver(ACallback: TOpsStreamCallback);
begin
  FObserver := ACallback;
end;

procedure TOpsShared.DispatchActivity(const AEvents: TActivityEvents);
var
  Cb: TActivityObserver;
  Sinks: array of IActivitySink;
  I, N: Integer;
begin
  if Length(AEvents) = 0 then
    Exit;
  FMuActivity.Acquire;
  try
    Cb := FActivityObserver;
    N := Length(FActivitySinks);
    SetLength(Sinks, N);
    for I := 0 to N - 1 do
      Sinks[I] := FActivitySinks[I].Sink;
  finally
    FMuActivity.Release;
  end;
  { 观察者失败/抛错不得回卷已提交事实，也不得打断 turn（§9.44 D）。 }
  if Assigned(Cb) then
  try
    Cb(AEvents);
  except
    on E: TObject do
      ;
  end;
  for I := 0 to High(Sinks) do
    if Sinks[I] <> nil then
    try
      Sinks[I].OnActivity(AEvents);
    except
      on E: TObject do
        ;
    end;
end;

function TOpsShared.AddActivitySink(const ASink: IActivitySink): Int64;
var
  N: Integer;
begin
  Result := 0;
  if ASink = nil then
    Exit;
  FMuActivity.Acquire;
  try
    Inc(FActivitySinkSeq);
    N := Length(FActivitySinks);
    SetLength(FActivitySinks, N + 1);
    FActivitySinks[N].Id := FActivitySinkSeq;
    FActivitySinks[N].Sink := ASink;
    Result := FActivitySinkSeq;
  finally
    FMuActivity.Release;
  end;
end;

procedure TOpsShared.RemoveActivitySink(AId: Int64);
var
  I, J: Integer;
begin
  if AId <= 0 then
    Exit;
  FMuActivity.Acquire;
  try
    J := 0;
    for I := 0 to High(FActivitySinks) do
      if FActivitySinks[I].Id <> AId then
      begin
        if J <> I then
          FActivitySinks[J] := FActivitySinks[I];
        Inc(J);
      end;
    SetLength(FActivitySinks, J);
  finally
    FMuActivity.Release;
  end;
end;

procedure TOpsShared.SetActivityObserver(ACallback: TActivityObserver);
begin
  FMuActivity.Acquire;
  try
    FActivityObserver := ACallback;
  finally
    FMuActivity.Release;
  end;
end;

procedure TOpsShared.ActivityBegin(const ATurnId: string);
var
  Evs: TActivityEvents;
begin
  FMuActivity.Acquire;
  try
    code888.runtime.activity.ActivityBegin(FActivity, ATurnId, 'Inferring', Evs);
  finally
    FMuActivity.Release;
  end;
  DispatchActivity(Evs);
end;

procedure TOpsShared.ActivityAttempt(AAttempt: Integer);
var
  Evs: TActivityEvents;
begin
  FMuActivity.Acquire;
  try
    code888.runtime.activity.ActivityAttempt(FActivity, AAttempt, Evs);
  finally
    FMuActivity.Release;
  end;
  DispatchActivity(Evs);
end;

procedure TOpsShared.ActivityEnd(ACancelled: Boolean);
var
  Evs: TActivityEvents;
  LState: string;
begin
  if ACancelled then
    LState := 'Cancelled'
  else
    LState := 'Idle';
  FMuActivity.Acquire;
  try
    code888.runtime.activity.ActivityEnd(FActivity, LState, ACancelled, Evs);
  finally
    FMuActivity.Release;
  end;
  DispatchActivity(Evs);
end;

procedure TOpsShared.ClearActivityLocked;
begin
  FActivity := Default(TActivityState);
  FActivity.Snap.Closed := True;
end;

procedure TOpsShared.ActivityClear;
begin
  FMuActivity.Acquire;
  try
    ClearActivityLocked;
  finally
    FMuActivity.Release;
  end;
end;

function TOpsShared.ActivitySnapshot: TActivitySnapshot;
begin
  FMuActivity.Acquire;
  try
    Result := code888.runtime.activity.ActivitySnapshotOf(FActivity);
  finally
    FMuActivity.Release;
  end;
end;

procedure TOpsShared.ActivityApplyObserved(const ADelta: TStreamDelta);
var
  Evs: TActivityEvents;
  Ok: Boolean;
begin
  FMuActivity.Acquire;
  try
    code888.runtime.activity.ActivityApplyDelta(FActivity, ADelta, Evs, Ok);
  finally
    FMuActivity.Release;
  end;
  if Ok then
    DispatchActivity(Evs);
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

function TSubagentOpsPart.AskConfirm(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  if (FShared = nil) or (not Assigned(FShared.Confirm)) then
    Exit(False);
  Result := FShared.Confirm(AName, AReason, AApproved, AFeedback, AAlways);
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

function TSubagentOpsPart.ApprovalPutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := False;
  if FShared = nil then
    Exit;
  Result := FShared.ApprovalPutAlways(AKey, AApproved);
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

function TSubagentOpsPart.GetSystemText: string;
begin
  Result := '';
  if FShared <> nil then
    Result := FShared.SystemText;
end;

function TTurnOpsPart.AskConfirm(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  if (FShared = nil) or (not Assigned(FShared.Confirm)) then
    Exit(False);
  Result := FShared.Confirm(AName, AReason, AApproved, AFeedback, AAlways);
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

function TTurnOpsPart.ApprovalPutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := False;
  if FShared = nil then
    Exit;
  Result := FShared.ApprovalPutAlways(AKey, AApproved);
end;

function TTurnOpsPart.NowStr: string;
begin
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

{ K74 异步 turn：交出 request 簇那台状态机（宿主藏在执行件后面，调用方
  只见机器）。与 RequestFold 同一份判定，后者是它的同步驱动。 }
function TTurnOpsPart.NewRequestMachine(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec): TRequestMachine;
begin
  Result := nil;
  if (FShared = nil) or (FShared.Request = nil) then
    Exit;
  Result := FShared.Request.NewMachine(AMsgs, ATools);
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

procedure TTurnOpsPart.ActivityBegin(const ATurnId: string);
begin
  if FShared <> nil then
    FShared.ActivityBegin(ATurnId);
end;

procedure TTurnOpsPart.ActivityEnd(ACancelled: Boolean);
begin
  if FShared <> nil then
    FShared.ActivityEnd(ACancelled);
end;

procedure TTurnOpsPart.ActivityAttempt(AAttempt: Integer);
begin
  if FShared <> nil then
    FShared.ActivityAttempt(AAttempt);
end;

procedure TRequestOpsPart.ActivityAttempt(AAttempt: Integer);
begin
  if FShared <> nil then
    FShared.ActivityAttempt(AAttempt);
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
  if FShared = nil then
    Exit;
  { MC3：活动视图始终维护（无观察者也供快照读取）；raw 观察者随后照旧。 }
  FShared.ActivityApplyObserved(ADelta);
  if Assigned(FShared.Observer) then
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
    (code888.provider.ProviderEstimateMessageTokens(AMsgs) > K.TokenBudget);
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

function TRequestOpsPart.GetSystemText: string;
begin
  Result := '';
  if FShared <> nil then
    Result := FShared.SystemText;
end;

procedure OpsMcpTick(AStore: TMcpStore; ANowMs: Int64);
begin
  if AStore = nil then Exit;
  { T-24：PollOnce + 断线重连（backoff/in-flight 复用 store 单源）。 }
  McpSupervise(AStore, ANowMs);
end;

end.
