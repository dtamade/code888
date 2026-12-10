program test_steer;

{**
 * Wave 2 刀 5 steer 门测（runtime 模块）。
 * stCurrent 并入当前 turn（轮次边界取用 + 重推理，陈旧 ToolCalls 跳过）；
 * stNext 等价 admit 排队；空文本拒收；取消保留未取用。
 * 对照 codex TurnInputMode（借路由语义，拒 mailbox 跨会话）
 * + opencode 保留语义 + grok 取消三态。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.test,
  nextpas.core.sync,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.time,
  nextpas.core.time.cpu,
  nextpas.core.process.sandbox,
  nextpas.core.platform.process.spawn,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.budget,
  code888.runtime.cluster,
  code888.runtime.queue,
  code888.runtime.jobs,
  code888.runtime.sched,
  code888.tools.flock,
  code888.runtime.state,
  code888.runtime.activity,
  code888.runtime.steer,
  code888.runtime.subagent,
  code888.runtime.turn,
  code888.runtime.env,
  code888.runtime.config,
  code888.runtime.retry,
  code888.config,
  code888.hooks,
  code888.tools,
  code888.tools.base,
  code888.workspace.permission;

var
  T: TTestSuite;

{ ── 探针工具（正常不应被执行：steer 到即重定向） ───────────────────────── }

var
  ProbeExecCount: Integer;

function ToolSteerProbe(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Inc(ProbeExecCount);
  AResult := MakeToolResultOkText('', 'probe ok');
  Result := True;
end;

procedure RegisterProbe;
var
  B: IJsonBuilder;
begin
  ClearTools;
  ProbeExecCount := 0;
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  CheckTrue(RegisterTool('SteerProbe', 'steer probe', TOwnedJson(B.ToString),
    pcRead, seNone, @ToolSteerProbe), 'register probe');
end;

{ ── 脚本 provider（首轮返 probe tool_use；次轮收尾文本） ────────────────── }

{ T-5：临时文件登记（同 T-1..T-4 单源纪律）。本套件写的 .toml 夹具此前从不
  删除——实测单跑残留 2 个；只清本进程登记过的路径。 }
var
  GTestTempPaths: array of string;

function TrackTempPath(const APath: string): string;
begin
  SetLength(GTestTempPaths, Length(GTestTempPaths) + 1);
  GTestTempPaths[High(GTestTempPaths)] := APath;
  Result := APath;
end;

procedure CleanupTempPaths;
var
  I: Integer;
begin
  for I := 0 to High(GTestTempPaths) do
  begin
    try
      RemoveAll(GTestTempPaths[I]);
    except
    end;
  end;
  SetLength(GTestTempPaths, 0);
end;

type
  TSteerScriptProvider = class(TInterfacedObject, TLLMProvider)
  public
    Rt: TRuntime;
    InjectOnFirst: Boolean;
    Injected: Boolean;
    CallCount: Integer;
    SawSteerText: Boolean;
    SteerNeedle: string;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure TSteerScriptProvider.SetAPIKey(const Key: string);
begin
end;

function TSteerScriptProvider.APIKey: string;
begin
  Result := '';
end;

procedure TSteerScriptProvider.SetKeyEnvName(const AName: string);
begin
end;

function TSteerScriptProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TSteerScriptProvider.SetBaseURL(const URL: string);
begin
end;

function TSteerScriptProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  I, J: Integer;
begin
  Inc(CallCount);
  if InjectOnFirst and (CallCount = 1) and (not Injected) then
  begin
    { turn 进行中提交 steer（与 turn 同线程：盒锁守卫保证并发安全；
      经 Steer 端口，旧 SteerTurnText 垫片不再使用） }
    Rt.Steer.SteerText('redirect now', stCurrent);
    Injected := True;
  end;
  if CallCount = 1 then
  begin
    SetLength(D, 3);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_probe';
    D[0].ToolName := 'SteerProbe';
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_probe';
    D[1].ToolInput := TOwnedJson('{}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkMessageEnd;
    D[2].FinishReason := frToolCalls;
    D[2].Done := True;
  end
  else
  begin
    for I := 0 to High(Messages) do
      for J := 0 to High(Messages[I].Parts) do
        if (Messages[I].Parts[J].Kind = pkText) and
          (Pos(SteerNeedle, Messages[I].Parts[J].Text) > 0) then
          SawSteerText := True;
    SetLength(D, 2);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkTextDelta;
    D[0].Text := 'steered final';
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkMessageEnd;
    D[1].FinishReason := frStop;
    D[1].Done := True;
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TSteerScriptProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function CountKind(ASession: TSession; const AKind: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to ASession.EventCount - 1 do
    if ASession.GetEvent(I).Kind = AKind then
      Inc(Result);
end;

{ ── 盒语义 ──────────────────────────────────────────────────────────────── }

procedure TestBoxOrder;
var
  Box: TSteerBox;
  Item: TSteerItem;
begin
  Box := TSteerBox.Create;
  try
    CheckFalse(Box.HasPending, 'empty start');
    CheckEqual(Int64(0), Int64(Box.PendingCount), 'count 0');
    Box.Submit(MakeSteerItem('s1', 'first', stCurrent));
    Box.Submit(MakeSteerItem('s2', 'second', stCurrent));
    CheckTrue(Box.HasPending, 'has pending');
    CheckEqual(Int64(2), Int64(Box.PendingCount), 'count 2');
    CheckTrue(Box.TakePending(Item), 'take 1');
    CheckEqual('s1', Item.Id, 'fifo 1');
    CheckEqual('first', Item.Text, 'text 1');
    CheckTrue(Box.TakePending(Item), 'take 2');
    CheckEqual('s2', Item.Id, 'fifo 2');
    CheckFalse(Box.TakePending(Item), 'empty take false');
    CheckEqual(Int64(0), Int64(Box.DroppedCount), 'no drops');
  finally
    Box.Free;
  end;
end;

procedure TestBoxCapDrop;
var
  Box: TSteerBox;
  Item: TSteerItem;
  I: Integer;
begin
  Box := TSteerBox.Create;
  try
    for I := 1 to kSteerMaxPending + 2 do
      Box.Submit(MakeSteerItem('s' + IntToStr(I), 't' + IntToStr(I),
        stCurrent));
    CheckEqual(Int64(kSteerMaxPending), Int64(Box.PendingCount), 'capped');
    CheckEqual(Int64(2), Int64(Box.DroppedCount), 'dropped 2');
    { 满时丢最旧：队首应为第 3 条 }
    CheckTrue(Box.TakePending(Item), 'take head');
    CheckEqual('s3', Item.Id, 'oldest dropped');
    Box.Clear;
    CheckFalse(Box.HasPending, 'cleared');
    CheckEqual(Int64(0), Int64(Box.DroppedCount), 'clear resets dropped');
  finally
    Box.Free;
  end;
end;

procedure TestClearResetsDropped;
var
  Box: TSteerBox;
  I: Integer;
begin
  { Audit fix: Clear must reset FDropped, not just the queue. }
  Box := TSteerBox.Create;
  try
    for I := 1 to kSteerMaxPending + 1 do
      Box.Submit(MakeSteerItem('s' + IntToStr(I), 't' + IntToStr(I),
        stCurrent));
    CheckTrue(Box.DroppedCount > 0, 'dropped recorded');
    Box.Clear;
    CheckEqual(Int64(0), Int64(Box.DroppedCount), 'dropped reset');
    CheckFalse(Box.HasPending, 'queue emptied');
  finally
    Box.Free;
  end;
end;

procedure TestTargetStr;
begin
  CheckEqual('current', SteerTargetToStr(stCurrent), 'current str');
  CheckEqual('next', SteerTargetToStr(stNext), 'next str');
end;

{ ── 取用落盘 ────────────────────────────────────────────────────────────── }

procedure TestDrainToSession;
var
  Box: TSteerBox;
  Sess: TSession;
  Msg: TMessage;
  Before: Integer;
begin
  Box := TSteerBox.Create;
  Sess := TSession.Create('steer-drain');
  try
    Box.Submit(MakeSteerItem('st1', 'hello steer', stCurrent));
    Before := Sess.MessageCount;
    CheckTrue(DrainSteerToSession(Box, Sess, 't0', Msg), 'drain ok');
    CheckEqual(Ord(mrUser), Ord(Msg.Role), 'drained msg is user');
    CheckTrue(Pos('hello steer', Msg.Parts[0].Text) > 0, 'drained text');
    CheckEqual(Int64(Before + 1), Int64(Sess.MessageCount), 'recorded');
    CheckFalse(DrainSteerToSession(Box, Sess, 't0', Msg), 'empty false');
    CheckFalse(DrainSteerToSession(nil, Sess, 't0', Msg), 'nil box false');
  finally
    Sess.Free;
    Box.Free;
  end;
end;

{ ── 入口语义 ────────────────────────────────────────────────────────────── }

procedure TestBlankRejected;
var
  Sess: TSession;
  Rt: TRuntime;
  Raised: Boolean;
begin
  Sess := TSession.Create('steer-blank');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Raised := False;
    try
      Rt.Steer.SteerText('   ', stCurrent);
    except
      on E: EClusterRuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'blank steer rejected');
    CheckEqual(Int64(0), Int64(Rt.Steer.Box.PendingCount), 'box untouched');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestNextQueues;
var
  Sess: TSession;
  Rt: TRuntime;
  QId: string;
begin
  Sess := TSession.Create('steer-next');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    QId := Rt.Steer.SteerText('later please', stNext);
    CheckTrue(QId <> '', 'queue id returned');
    CheckEqual(Int64(1), Int64(Rt.Queue.Count), 'queued');
    CheckEqual(Int64(0), Int64(Rt.Steer.Box.PendingCount), 'box empty');
    CheckTrue(Rt.Queue.RunNext, 'run queued steer');
    CheckEqual(Int64(0), Int64(Rt.Queue.Count), 'drained');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ ── turn 中重定向（核心语义） ───────────────────────────────────────────── }

procedure TestMidTurnRedirect;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TSteerScriptProvider;
  Msg: TMessage;
begin
  RegisterProbe;
  Sess := TSession.Create('steer-mid');
  Rt := TRuntime.Create;
  try
    Prov := TSteerScriptProvider.Create;
    Prov.Rt := Rt;
    Prov.InjectOnFirst := True;
    Prov.SteerNeedle := 'redirect now';
    Rt.SetProvider(Prov);
    Rt.BindSession(Sess, False);
    Rt.SetTools(ListToolSpecs);
    Rt.RunTurnText('go');

    { 首轮 provider 被调用后提交 steer；轮次边界取用 → 第二次推理 }
    CheckEqual(Int64(2), Int64(Prov.CallCount), 're-inferred after steer');
    CheckTrue(Prov.SawSteerText, 'steer visible to re-infer');
    { 陈旧 ToolCalls 跳过：探针工具一次未执行 }
    CheckEqual(Int64(0), Int64(ProbeExecCount), 'stale tool skipped');
    { 意图审计事件落轨 }
    CheckEqual(Int64(1), Int64(CountKind(Sess, EK_USER_MESSAGE_STEERED)),
      'steered event');
    { 取用消息本体落盘：user(go)/asst(tool_use)/user(steer)/asst(final) }
    CheckEqual(Int64(4), Int64(Sess.MessageCount), '4 messages');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrUser), Ord(Msg.Role), 'drained is user');
    CheckTrue(Pos('redirect now', Msg.Parts[0].Text) > 0, 'drained text');
    Msg := Sess.GetMessage(3);
    CheckTrue(Pos('steered final', Msg.Parts[0].Text) > 0, 'final text');
    CheckEqual(Int64(0), Int64(Rt.Steer.Box.PendingCount), 'box empty');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestCancelPreserves;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TSteerScriptProvider;
begin
  RegisterProbe;
  Sess := TSession.Create('steer-cancel');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Rt.Steer.SteerText('keep me', stCurrent);
    Rt.Cancel;
    CheckEqual(Int64(1), Int64(Rt.Steer.Box.PendingCount),
      'cancel preserves steer');
    { 取消后仍可跑：保留的 steer 在轮次边界被消费 }
    Prov := TSteerScriptProvider.Create;
    Prov.InjectOnFirst := False;
    Prov.SteerNeedle := 'keep me';
    Rt.SetProvider(Prov);
    Rt.BindSession(Sess, False);
    Rt.SetTools(ListToolSpecs);
    Rt.RunTurnText('go');
    CheckTrue(Prov.SawSteerText, 'preserved steer consumed');
    CheckEqual(Int64(0), Int64(ProbeExecCount), 'stale tool skipped');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ ── K2 宿主能力拆分契约：任一 ITurnHost 实现必经链式继承暴露全部小接口，
   TTurnRunner.Create 全量解析成功。桩只证聚合不断链，行为由 cluster 真宿主覆盖。 ── }

type
  { 与 TRuntimeTurnHost 同规则：小接口须显式列出，否则 QueryInterface 不应答 }
  TStubTurnHost = class(TInterfacedObject, ITurnHost,
    IBudgetHost, IApprovalHost, IToolCtxHost, IHookHost, IDrainHost,
    IContextHost, IRequestHost, IFinishHost, ITeamHost)
  public
    function Session: TSession;
    function BudgetMgr: TRuntimeBudget;
    function StateMgr: TRuntimeState;
    function ApprovalHas(const AKey: string; out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string; out AApproved: Boolean;
      out AFeedback: string; out AAlways: Boolean): Boolean;
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    function AcquireExecCtx: TExecCtx;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AllTools: TToolSpecArray;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
    function SubHost: ISubagentHost;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    function SubagentRegistry: TSubagentRegistry;
    function JobRegistry: TJobRegistry;
    { E1：桩不门控，行为由真宿主覆盖 }
    function SchedGate: TSchedGate;
    { E3：桩不锁路径，行为由真宿主覆盖 }
    function PathLocks: TPathLockTable;
    function DrainJobs(out AMsg: TMessage): Boolean;
    function DrainInterject(out AMsg: TMessage): Boolean;
    function DrainSteer(out AMsg: TMessage): Boolean;
    function NowTs: string;
    function RequestAndFoldResilient(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    procedure SetStateByEnum(AState: Integer);
    function CancelPending: Boolean;
  end;

function TStubTurnHost.Session: TSession;
begin
  Result := nil;
end;

function TStubTurnHost.BudgetMgr: TRuntimeBudget;
begin
  Result := nil;
end;

function TStubTurnHost.StateMgr: TRuntimeState;
begin
  Result := nil;
end;

function TStubTurnHost.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  AApproved := False;
  Result := False;
end;

procedure TStubTurnHost.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
end;

function TStubTurnHost.ApprovalPutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := False;
end;

function TStubTurnHost.HasConfirmCallback: Boolean;
begin
  Result := False;
end;

function TStubTurnHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AApproved := False;
  AFeedback := '';
  AAlways := False;
  Result := False;
end;

procedure TStubTurnHost.InjectToolContext;
begin
end;

function TStubTurnHost.AcquireToolCtx: TToolContext;
begin
  Result := Default(TToolContext);
end;

function TStubTurnHost.AcquireExecCtx: TExecCtx;
begin
  { L6 T2：stub 无 env，投影走 Resolve 缺省。 }
  Result := ExecCtxFromToolCtx(Default(TToolContext));
end;

function TStubTurnHost.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := Default(TPermissionContext);
end;

function TStubTurnHost.AllTools: TToolSpecArray;
begin
  Result := nil;
end;

function TStubTurnHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := hfrContinue;
end;

procedure TStubTurnHost.DeductBudget(ATokens, ATools: Int64);
begin
end;

function TStubTurnHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  Result := 0;
end;

procedure TStubTurnHost.AppendTurnFinished(const AReason: string);
begin
end;

function TStubTurnHost.FinishWithText(const AReason: string): Boolean;
begin
  Result := False;
end;

function TStubTurnHost.AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
begin
  Result := False;
end;

function TStubTurnHost.SubHost: ISubagentHost;
begin
  Result := nil;
end;

function TStubTurnHost.RegisterSubagentStart(const ACall: TToolCall;
  const ATs: string): Integer;
begin
  Result := -1;
end;

procedure TStubTurnHost.RegisterSubagentEnd(AIndex: Integer;
  const AOutput: string; AOk, ACancelled: Boolean);
begin
end;

function TStubTurnHost.SubagentRegistry: TSubagentRegistry;
begin
  Result := nil;
end;

function TStubTurnHost.JobRegistry: TJobRegistry;
begin
  Result := nil;
end;

function TStubTurnHost.SchedGate: TSchedGate;
begin
  Result := nil;
end;

function TStubTurnHost.PathLocks: TPathLockTable;
begin
  Result := nil;
end;

function TStubTurnHost.DrainJobs(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := False;
end;

function TStubTurnHost.DrainInterject(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := False;
end;

function TStubTurnHost.DrainSteer(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := False;
end;

function TStubTurnHost.NowTs: string;
begin
  Result := '';
end;

function TStubTurnHost.RequestAndFoldResilient(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
begin
  AAsst := Default(TMessage);
  ADeltas := nil;
  AThinkMs := nil;
  Result := False;
end;

procedure TStubTurnHost.SetStateByEnum(AState: Integer);
begin
end;

function TStubTurnHost.CancelPending: Boolean;
begin
  Result := False;
end;

procedure TestK2HostSmallInterfaces;
var
  Stub: ITurnHost;
  HB: IBudgetHost;
  HA: IApprovalHost;
  HT: IToolCtxHost;
  HH: IHookHost;
  HD: IDrainHost;
  HC: IContextHost;
  HR: IRequestHost;
  HF: IFinishHost;
  HM: ITeamHost;
  Runner: TTurnRunner;
  Rejected: Boolean;
begin
  Stub := TStubTurnHost.Create;
  CheckTrue(Stub.QueryInterface(IBudgetHost, HB) = 0, 'budget reachable');
  CheckTrue(Stub.QueryInterface(IApprovalHost, HA) = 0, 'approval reachable');
  CheckTrue(Stub.QueryInterface(IToolCtxHost, HT) = 0, 'toolctx reachable');
  CheckTrue(Stub.QueryInterface(IHookHost, HH) = 0, 'hook reachable');
  CheckTrue(Stub.QueryInterface(IDrainHost, HD) = 0, 'drain reachable');
  CheckTrue(Stub.QueryInterface(IContextHost, HC) = 0, 'context reachable');
  CheckTrue(Stub.QueryInterface(IRequestHost, HR) = 0, 'request reachable');
  CheckTrue(Stub.QueryInterface(IFinishHost, HF) = 0, 'finish reachable');
  CheckTrue(Stub.QueryInterface(ITeamHost, HM) = 0, 'team reachable');
  { 桩 SubHost=nil：Create 必须 fail-fast 拒收（真宿主由 cluster 配齐，
    成功路径由本套件其余 8 个真集群用例覆盖） }
  Rejected := False;
  try
    Runner := TTurnRunner.Create(Stub);
    Runner.Free;
  except
    on E: ECore do
      Rejected := True;
  end;
  CheckTrue(Rejected, 'nil subhost rejected');
end;

{ K2.3 分野 parity：steer 盒 / queue / jobs 三有界语义各守其位；
  cap 同值 8 系有意同量级（锁守卫跨线程盒 vs 无锁环形 vs 落轨淘汰表，不共享实现） }
procedure TestK23BoundedParity;
var
  Box: TSteerBox;
  Q: TInputQueue;
  Item: TSteerItem;
  QItem: TQueuedInput;
  I: Integer;
begin
  CheckEqual(Int64(8), Int64(kSteerMaxPending), 'steer cap pinned');
  CheckEqual(Int64(8), Int64(kJobMaxJobs), 'jobs cap pinned');
  Box := TSteerBox.Create;
  Q := TInputQueue.Create;
  try
    for I := 1 to kSteerMaxPending + 1 do
      Box.Submit(MakeSteerItem('s' + IntToStr(I), 't', stCurrent));
    CheckEqual(Int64(kSteerMaxPending), Int64(Box.PendingCount), 'steer capped not grown');
    CheckEqual(Int64(1), Int64(Box.DroppedCount), 'steer drops oldest countable');
    CheckTrue(Box.TakePending(Item), 'steer fifo take');
    CheckEqual('s2', Item.Id, 'steer oldest dropped');
    QItem := Default(TQueuedInput);
    for I := 1 to 9 do
    begin
      QItem.QueueId := 'q' + IntToStr(I);
      Q.Enqueue(QItem);
    end;
    CheckEqual(Int64(9), Int64(Q.Count), 'queue unbounded grows');
    CheckTrue(Q.DequeueHead(QItem), 'queue fifo take');
    CheckEqual('q1', QItem.QueueId, 'queue fifo order');
  finally
    Q.Free;
    Box.Free;
  end;
end;

{ 窄面回归：8 方法主面 + 五端口存在且旧兼容面已删除。
  生存断言走真 TRuntime 实例（非重实现）；删除断言走编译期——本文件引用
  任何已删成员即编译失败，故此处仅断言端口可用 + 主面可跑。 }
procedure TestNarrowSurfacePorts;
var
  Sess: TSession;
  Rt: TRuntime;
begin
  Sess := TSession.Create('steer-narrow');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    CheckTrue(Rt.Queue <> nil, 'Queue port present');
    CheckTrue(Rt.Steer <> nil, 'Steer port present');
    CheckTrue(Rt.Jobs <> nil, 'Jobs port present');
    CheckTrue(Rt.Subagents <> nil, 'Subagents port present');
    CheckTrue(Rt.Assembly <> nil, 'Assembly port present');
    CheckEqual(Int64(0), Int64(Rt.Queue.Count), 'queue empty');
    CheckEqual(Int64(0), Int64(Rt.Jobs.Count), 'jobs empty');
    CheckEqual(Int64(0), Int64(Rt.Subagents.Count), 'subagents empty');
    Rt.RunTurnText('hi narrow');
    CheckEqual('Idle', Rt.GetState.State, 'main turn idle via narrow surface');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ H-E 反哺候选落位：关停期许可谓词。nil = 永许（默认），False 即
  RunMachine 不建机器（调用方走既有同步回落，无票据可泄）。纯谓词，
  无真关停时序。 }
function DenyAllowed: Boolean;
begin
  Result := False;
end;

function AllowAllowed: Boolean;
begin
  Result := True;
end;

var
  GatePumpSubmitted: Boolean;
  GActLock: ISpinLock;
  GActBegins, GActEnds: Integer;
  GActText: string;
  GActEndCancelled: Boolean;

procedure CollectActivity(const AEvents: TActivityEvents);
var
  I: Integer;
begin
  if GActLock = nil then
    Exit;
  GActLock.Acquire;
  try
    for I := 0 to High(AEvents) do
    begin
      case AEvents[I].Kind of
        aekBegin: Inc(GActBegins);
        aekEnd:
          begin
            Inc(GActEnds);
            GActEndCancelled := AEvents[I].Cancelled;
          end;
        aekBlockAppend: GActText := GActText + AEvents[I].Text;
      end;
    end;
  finally
    GActLock.Release;
  end;
end;

type
  { 拒收探针泵：deny 路径下零调用（门漏判即第一个被摸到）；放行路径下
    转交真池（fake completion 有推送面，泵吞任务 = turn 永挂 Inferring，
    正是 H-E 要消灭的语义——探针泵永不吞）。 }
  TGatProbePump = class(TInterfacedObject, ILLMPumpSubmit)
  private
    FPool: IThreadPool;
  public
    constructor Create(APool: IThreadPool);
    procedure Submit(AProc: TPumpProc; AData: Pointer);
  end;

constructor TGatProbePump.Create(APool: IThreadPool);
begin
  inherited Create;
  FPool := APool;
end;

procedure TGatProbePump.Submit(AProc: TPumpProc; AData: Pointer);
begin
  GatePumpSubmitted := True;
  FPool.SubmitDirect(AData, AProc);
end;

{ 有界等 turn 回 Idle（异步泵续跑在池线程上；超时即红，不永等）。 }
function WaitTurnIdle(ARt: TRuntime; ATimeoutMs: Int64): Boolean;
var
  T0: Int64;
begin
  T0 := GetTickCount64;
  repeat
    if ARt.GetState.State = 'Idle' then
      Exit(True);
    MsSleep(5);
  until GetTickCount64 - T0 > UInt64(ATimeoutMs);
  Result := ARt.GetState.State = 'Idle';
end;

{ ── R-B82 MC2b-S2：取消保留部分输出（runtime 切片） ───────────────────
  推送型 completion 先发一段文本再扣住；主线程 RequestCancel 后放行。
  期望：会话里落一条 Cancelled=True 的 assistant 消息，文本 == 已流出
  前缀；events.jsonl 的 message_appended payload 带 cancelled:true；下一
  轮 provider 请求能看到该消息（五仓共识：保留进上下文，不过滤）。 }

type
  TPartialPushArgs = record
    Comp: ILLMCompletion;
    Sink: ILLMDeltaSink;
  end;
  PPartialPushArgs = ^TPartialPushArgs;

  TPartialPushCompletion = class(TInterfacedObject, ILLMCompletion,
    ILLMCompletionPush)
  private
    FEntered: IEvent;
    FRelease: IEvent;
    FIndex: Integer;
    FPushed: Boolean;
  public
    NormalEnd: Boolean;
    constructor Create(const AEntered, ARelease: IEvent);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
    function StartPush(const ASink: ILLMDeltaSink;
      const APump: ILLMPumpSubmit): Boolean;
  end;

  TPartialProvider = class(TInterfacedObject, TLLMProvider)
  public
    Entered: IEvent;
    Release: IEvent;
    CallCount: Integer;
    NormalEnd: Boolean;
    SawPartial: Boolean;
    SawCancelled: Boolean;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure PartialPumpProc(AData: Pointer); forward;

constructor TPartialPushCompletion.Create(const AEntered, ARelease: IEvent);
begin
  inherited Create;
  FEntered := AEntered;
  FRelease := ARelease;
  FIndex := 0;
  FPushed := False;
  NormalEnd := False;
end;

function TPartialPushCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  Delta := EmptyStreamDelta;
  case FIndex of
    0:
      begin
        Delta.Kind := sdkTextDelta;
        Delta.Text := 'half answer';
        Inc(FIndex);
        Exit(True);
      end;
    1:
      begin
        { 已流出前缀已交给 sink；扣住直到主线程取消并放行。 }
        FEntered.SetEvent;
        FRelease.WaitTimeout(20000000000);
        FIndex := 2;
        if NormalEnd then
        begin
          Delta := Default(TStreamDelta);
          Delta.Kind := sdkMessageEnd;
          Delta.FinishReason := frStop;
          Delta.Done := True;
          Exit(True);
        end;
        Exit(False);
      end;
  end;
  Result := False;
end;

procedure TPartialPushCompletion.Cancel;
begin
end;

function TPartialPushCompletion.StartPush(const ASink: ILLMDeltaSink;
  const APump: ILLMPumpSubmit): Boolean;
var
  A: PPartialPushArgs;
begin
  Result := False;
  if (ASink = nil) or (APump = nil) or FPushed then
    Exit;
  FPushed := True;
  New(A);
  A^.Comp := Self;
  A^.Sink := ASink;
  APump.Submit(@PartialPumpProc, A);
  Result := True;
end;

procedure PartialPumpProc(AData: Pointer);
var
  A: PPartialPushArgs;
  D: TStreamDelta;
begin
  A := PPartialPushArgs(AData);
  if A = nil then
    Exit;
  while A^.Comp.NextDelta(D) do
    if not A^.Sink.OnDelta(D) then
      Break;
  A^.Sink.OnStreamEnd('');
  A^.Comp := nil;
  A^.Sink := nil;
  Dispose(A);
end;

procedure TPartialProvider.SetAPIKey(const Key: string);
begin
end;

function TPartialProvider.APIKey: string;
begin
  Result := '';
end;

procedure TPartialProvider.SetKeyEnvName(const AName: string);
begin
end;

function TPartialProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TPartialProvider.SetBaseURL(const URL: string);
begin
end;

function TPartialProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  C: TPartialPushCompletion;
  I, J: Integer;
  Found: Boolean;
begin
  Inc(CallCount);
  if CallCount = 1 then
  begin
    C := TPartialPushCompletion.Create(Entered, Release);
    C.NormalEnd := NormalEnd;
    Exit(C);
  end;
  { 次轮：证明部分回答留在模型输入（不过滤），且标记随消息可见。 }
  for I := 0 to High(Messages) do
  begin
    Found := False;
    for J := 0 to High(Messages[I].Parts) do
      if (Messages[I].Parts[J].Kind = pkText) and
        (Pos('half answer', Messages[I].Parts[J].Text) > 0) then
        Found := True;
    if Found then
    begin
      SawPartial := True;
      if Messages[I].Cancelled then
        SawCancelled := True;
    end;
  end;
  SetLength(D, 2);
  D[0] := EmptyStreamDelta;
  D[0].Kind := sdkTextDelta;
  D[0].Text := 'second done';
  D[1] := EmptyStreamDelta;
  D[1].Kind := sdkMessageEnd;
  D[1].FinishReason := frStop;
  D[1].Done := True;
  Result := TBufferedCompletion.Create(D);
end;

function TPartialProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ 等会话消息数达到 N（取消状态会被 RequestCancel 先置，不能当完成界）。 }
function WaitAssistantCount(ASess: TSession; AN: Integer;
  ATimeoutMs: Int64): Boolean;
var
  T0: Int64;
begin
  T0 := GetTickCount64;
  repeat
    if ASess.MessageCount >= AN then
      Exit(True);
    MsSleep(5);
  until GetTickCount64 - T0 > UInt64(ATimeoutMs);
  Result := ASess.MessageCount >= AN;
end;

function WaitActivityClosed(ARt: TRuntime; ATimeoutMs: Int64): Boolean;
var
  T0: Int64;
begin
  T0 := GetTickCount64;
  repeat
    if ARt.ActivitySnapshot.Closed then
      Exit(True);
    MsSleep(5);
  until GetTickCount64 - T0 > UInt64(ATimeoutMs);
  Result := ARt.ActivitySnapshot.Closed;
end;

function MessageTextOf(const M: TMessage): string;
var
  J: Integer;
begin
  Result := '';
  for J := 0 to High(M.Parts) do
    if M.Parts[J].Kind = pkText then
      Result := Result + M.Parts[J].Text;
end;

procedure TestActivityLiveSnapshot;
var
  Sess: TSession;
  Rt: TRuntime;
  Pool: IThreadPool;
  Pump: ILLMPumpSubmit;
  Prov: TPartialProvider;
  Act: TActivitySnapshot;
begin
  Sess := TSession.Create('mc3-activity');
  Rt := TRuntime.Create;
  Pool := ThreadPool(2);
  Prov := TPartialProvider.Create;
  try
    Prov.Entered := Event;
    Prov.Release := Event;
    Prov.NormalEnd := True;
    GActLock := SpinLock;
    GActBegins := 0;
    GActEnds := 0;
    GActText := '';
    GActEndCancelled := False;
    Rt.SetActivityObserver(@CollectActivity);
    Rt.SetProvider(Prov);
    Rt.BindSession(Sess, False);
    Pump := TGatProbePump.Create(Pool);
    CheckTrue(Rt.RunTurnMachine('activity please', Pump, Pool, nil, nil),
      'turn starts');
    CheckTrue(Prov.Entered.WaitTimeout(10000000000), 'stream entered');
    { 生成中：快照立即给当前内容，不等整轮结束。 }
    Act := Rt.ActivitySnapshot;
    CheckTrue(Act.TurnId <> '', 'live turn id');
    CheckEqual(1, Length(Act.Blocks), 'one live block');
    CheckEqual('half answer', Act.Blocks[0].Text, 'live prefix visible');
    CheckFalse(Act.Closed, 'live not closed mid-turn');
    Prov.Release.SetEvent;
    CheckTrue(WaitTurnIdle(Rt, 30000), 'turn completes');
    Act := Rt.ActivitySnapshot;
    CheckTrue(Act.Closed, 'terminal activity closed');
    CheckFalse(Act.Cancelled, 'normal completion not cancelled');
    CheckEqual('Idle', Act.State, 'terminal state');
    CheckEqual(1, GActBegins, 'begin event once');
    CheckEqual(1, GActEnds, 'end event once');
    CheckFalse(GActEndCancelled, 'end not cancelled');
  finally
    Rt.SetActivityObserver(nil);
    Prov.Release.SetEvent;
    if Pool <> nil then
      Pool.ShutdownTimeout(20000000000);
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestCancelKeepsPartialOutput;
var
  Sess, Restored: TSession;
  Home, WKey: string;
  Rt: TRuntime;
  Pool: IThreadPool;
  Pump: ILLMPumpSubmit;
  Release: IEvent;
  Prov: TPartialProvider;
  Act: TActivitySnapshot;
  M: TMessage;
  I: Integer;
  Found: Boolean;
  SawEvent, FoundPartial: Boolean;
begin
  Home := TempDir('', 'code888-message-defaults-');
  WKey := EncodeWorkspaceKey('/ws/rb82-cancel');
  Sess := TSession.Create('rb82-cancel', '/ws/rb82-cancel');
  Restored := nil;
  Rt := TRuntime.Create;
  Pool := ThreadPool(2);
  Prov := TPartialProvider.Create;
  try
    Prov.Entered := Event;
    Release := Event;
    Prov.Release := Release;
    GActLock := SpinLock;
    GActBegins := 0;
    GActEnds := 0;
    GActText := '';
    GActEndCancelled := False;
    Rt.SetActivityObserver(@CollectActivity);
    Rt.SetProvider(Prov);
    Rt.BindSession(Sess, False);
    Rt.Assembly.EnableSessionPersist(Home, WKey);
    Pump := TGatProbePump.Create(Pool);
    CheckTrue(Rt.RunTurnMachine('answer please', Pump, Pool, nil, nil),
      'turn starts');
    CheckTrue(Prov.Entered.WaitTimeout(10000000000),
      'provider stream entered');
    { MC3：生成中活动快照——当前块=已流出前缀，未终态。 }
    Act := Rt.ActivitySnapshot;
    CheckTrue(Act.TurnId <> '', 'activity turn id');
    CheckEqual(1, Length(Act.Blocks), 'activity one live block');
    CheckEqual('half answer', Act.Blocks[0].Text, 'activity live prefix');
    CheckFalse(Act.Closed, 'activity open while streaming');
    CheckTrue(Act.Seq > 0, 'activity live version');
    Rt.RequestCancel;
    Release.SetEvent;
    CheckTrue(WaitAssistantCount(Sess, 2, 30000),
      'cancelled turn settled with partial message');
    CheckTrue(WaitActivityClosed(Rt, 30000), 'activity closed at terminal');
    Act := Rt.ActivitySnapshot;
    CheckTrue(Act.Closed, 'activity terminal snapshot');
    CheckTrue(Act.Cancelled, 'activity cancelled flag');
    CheckEqual('Cancelled', Act.State, 'activity terminal state');
    CheckEqual(1, GActBegins, 'observer begin once');
    CheckEqual(1, GActEnds, 'observer end once');
    CheckTrue(GActEndCancelled, 'observer end cancelled');
    CheckTrue(Pos('half answer', GActText) > 0, 'observer saw prefix');

    { 一条 Cancelled=True 的 assistant 消息，文本 == 已流出前缀。 }
    Found := False;
    for I := 0 to Sess.MessageCount - 1 do
    begin
      M := Sess.GetMessage(I);
      if (M.Role = mrAssistant) and M.Cancelled then
      begin
        Found := True;
        CheckEqual('half answer', MessageTextOf(M), 'partial text kept');
        CheckEqual(Ord(mpCommentary), Ord(M.Phase), 'partial phase');
      end;
    end;
    CheckTrue(Found, 'cancelled partial message recorded');

    { events.jsonl payload 持久化 cancelled:true（不是瞬态状态）。 }
    SawEvent := False;
    for I := 0 to Sess.EventCount - 1 do
      if (Sess.GetEvent(I).Kind = EK_MESSAGE_APPENDED) and
        (Pos('"cancelled":true', string(Sess.GetEvent(I).Payload)) > 0) then
        SawEvent := True;
    CheckTrue(SawEvent, 'cancelled marker persisted in event payload');

    { 下一轮：部分回答留在模型输入（五仓共识），标记随消息可见。 }
    CheckTrue(Rt.RunTurnMachine('next turn', Pump, Pool, nil, nil),
      'next turn starts');
    CheckTrue(WaitTurnIdle(Rt, 30000), 'next turn returns to idle');
    CheckTrue(Prov.SawPartial, 'next request includes cancelled partial');
    CheckTrue(Prov.SawCancelled, 'next request sees cancelled flag');
    CheckTrue(Pool.WaitAllTimeout(30000000000), 'all turn writes settled');
    M := Sess.GetMessage(Sess.MessageCount - 1);
    CheckEqual('second done', MessageTextOf(M), 'new complete reply recorded');
    CheckFalse(M.Cancelled, 'new complete reply clears partial marker');
    for I := 0 to Sess.MessageCount - 1 do
      if MessageTextOf(Sess.GetMessage(I)) = 'half answer' then
        CheckTrue(Sess.GetMessage(I).Cancelled, 'old partial retains its own marker');
    Sess.FlushPersist;
    Rt.Free; Rt := nil;
    Sess.Free; Sess := nil;
    Restored := LoadSession(Home, WKey, 'rb82-cancel');
    Found := False;
    FoundPartial := False;
    for I := 0 to Restored.MessageCount - 1 do
    begin
      M := Restored.GetMessage(I);
      if MessageTextOf(M) = 'half answer' then
      begin
        FoundPartial := True;
        CheckTrue(M.Cancelled, 'restored partial remains cancelled');
      end;
      if MessageTextOf(M) = 'second done' then
      begin
        Found := True;
        CheckFalse(M.Cancelled, 'restored complete reply remains normal');
      end;
    end;
    CheckTrue(Found, 'restored complete reply exists');
    CheckTrue(FoundPartial, 'restored cancelled prefix exists');

  finally
    if Rt <> nil then Rt.SetActivityObserver(nil);
    Release.SetEvent;
    if Pool <> nil then
      Pool.ShutdownTimeout(20000000000);
    Rt.Free;
    Sess.Free;
    Restored.Free;
    RemoveAll(Home);
  end;
end;

procedure TestTurnAllowedGate;
var
  Rt: TRuntime;
  Sess: TSession;
  Pump: ILLMPumpSubmit;
  Pool: IThreadPool;
  Started: Boolean;
begin
  { H-E 反哺候选落位：`SetTurnAllowed` 真拒收分支（TRuntime 主面 →
    簇 → runner，阈值与 server 泵门同源；runtime 仍零 `uses server`）。
    deny 落在 `Create` 之前——无机器、无票据、泵与池零触碰，故断言可
    直写；放行路径走真池（fake completion 有推送面：探针泵若吞任务，
    turn 永挂 Inferring，正是 H-E 要消灭的语义——故探针泵只转交不吞，
    有界等回 Idle）。server 侧另有关停时序门测（test_agent H-E 三组）。
    注：经真实连接的端到端拒收走不到本门——drain 快路在 psAsyncDone 下
    先以具名 -32002 shed（`TurnFastSubmitRefused`），帧到不了
    `StartTurnMachine`；本门只覆盖竞态窗口（drain 放行后相位才推进到
    asyncDone）+ 直调 `Rt.RunTurnMachine` 者，故此处直驱 runner 即足。 }
  Sess := TSession.Create('steer-allowed');
  Rt := TRuntime.Create;
  Pool := ThreadPool(2);
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Pump := TGatProbePump.Create(Pool);
    { 拒绝：起没起成 + 泵零触碰（门漏判即泵先被摸到）。 }
    GatePumpSubmitted := False;
    Rt.SetTurnAllowed(@DenyAllowed);
    Started := Rt.RunTurnMachine('hi deny', Pump, Pool, nil, nil);
    CheckFalse(Started, 'denied gate starts nothing');
    CheckFalse(GatePumpSubmitted, 'denied gate never touches pump');
    { 允许：同形走通，异步续跑回 Idle（fake 零延迟）。 }
    Rt.SetTurnAllowed(@AllowAllowed);
    Started := Rt.RunTurnMachine('hi allow', Pump, Pool, nil, nil);
    CheckTrue(Started, 'allowed gate runs the turn');
    CheckTrue(WaitTurnIdle(Rt, 30000), 'allowed turn returns to idle');
    CheckTrue(GatePumpSubmitted, 'allowed path uses the pump');
    { 回永许：装配可逆（默认关，行为与现状逐字一致）。 }
    Rt.SetTurnAllowed(nil);
    Started := Rt.RunTurnMachine('hi default', Pump, Pool, nil, nil);
    CheckTrue(Started, 'cleared gate runs the turn');
    CheckTrue(WaitTurnIdle(Rt, 30000), 'default turn returns to idle');
  finally
    Pool.Shutdown;
    Rt.Free;
    Sess.Free;
  end;
end;

{ ── L6 T2：配置→窄片生产出口（B1 收口：配置值经 BuildExecCtx 到达窄片，
  不再静默缺省；界外存原值由 ToolExec pre-spawn 拒） ── }
procedure TestBuildExecCtxOverlaysLimits;
var
  Env: TRuntimeEnv;
  Fat: TToolContext;
  Narrow: TExecCtx;
begin
  Env := TRuntimeEnv.Create;
  try
    { 未配：投影零值保留（ToolExec 侧 Resolve 走 512/60 缺省）。 }
    Fat := Default(TToolContext);
    Fat.LogicalRoot := '/tmp';
    Narrow := Env.BuildExecCtx(Fat);
    CheckEqual(Int64(0), Narrow.ExecMemLimitMb, 'unset keeps zero');
    CheckEqual(Int64(0), Narrow.ExecCpuLimitS, 'unset keeps zero');
    CheckTrue(Narrow.LogicalRoot = '/tmp', 'projection carries root');
    { 已配界内：覆盖生效（生产 turn 窄槽读此值）。 }
    Env.SetExecMemLimitMb(1024);
    Env.SetExecCpuLimitS(120);
    Narrow := Env.BuildExecCtx(Fat);
    CheckEqual(Int64(1024), Narrow.ExecMemLimitMb, 'mem overlay applies');
    CheckEqual(Int64(120), Narrow.ExecCpuLimitS, 'cpu overlay applies');
    { 已配界外：存原值直达（ToolExec 侧 pre-spawn 拒，见 tools 门测）。 }
    Env.SetExecMemLimitMb(1);
    Env.SetExecCpuLimitS(99999);
    Narrow := Env.BuildExecCtx(Fat);
    CheckEqual(Int64(1), Narrow.ExecMemLimitMb, 'oor mem passes raw');
    CheckEqual(Int64(99999), Narrow.ExecCpuLimitS, 'oor cpu passes raw');
  finally
    Env.Free;
  end;
end;

{ E-series T-E6：sandbox 默认机会性收紧——未配 + 可用→workspace；
  未配 + 缺席→off；显式档位永不覆盖。可用性注入，不依赖真 bwrap。 }
procedure TestEngineOomProtectionOnce; forward;
procedure TestQuotaOverlayViaBuildExecCtx; forward;

procedure TestSandboxDefaultOpportunistic;
var
  Budget: TRuntimeBudget;
  Retry: TRuntimeRetry;
  Env: TRuntimeEnv;
  Cfg: TConfig;
  P: string;
begin
  Budget := TRuntimeBudget.Create;
  Retry := TRuntimeRetry.Create;
  Env := TRuntimeEnv.Create;
  try
    P := TrackTempPath(PathJoinN([GetTempDir, 'code888-sandbox-default-' +
      IntToStr(GetTickCount64 mod 1000000) + '.toml']));
    WriteFileText(P, 'x = 1' + #10);
    Cfg := TConfig.Create(P);
    try
      ApplyRuntimeConfigAvail(Budget, Retry, Env, Cfg, True);
      CheckTrue(Env.SandboxProfile = sbpWorkspace, 'unset plus bwrap gives workspace');
      ApplyRuntimeConfigAvail(Budget, Retry, Env, Cfg, False);
      CheckTrue(Env.SandboxProfile = sbpOff, 'unset without bwrap stays off');
    finally
      Cfg.Free;
    end;
    P := TrackTempPath(PathJoinN([GetTempDir, 'code888-sandbox-explicit-' +
      IntToStr(GetTickCount64 mod 1000000) + '.toml']));
    WriteFileText(P, '[tools]' + #10 + 'sandbox = "strict"' + #10);
    Cfg := TConfig.Create(P);
    try
      ApplyRuntimeConfigAvail(Budget, Retry, Env, Cfg, False);
      CheckFalse(Env.SandboxProfile = sbpOff, 'explicit strict survives missing bwrap');
    finally
      Cfg.Free;
    end;
  finally
    Env.Free;
    Retry.Free;
    Budget.Free;
  end;
end;

{ E-series T-E9：引擎自保一次调用——首调真写记码，重入回记码零副作用；
  失败 fail-soft（调用方不判，不拒启）。
  有意义断言（非 tautology）：越界哨兵恒 INVALID（no-op stub 必败）；
  -200 真调码与直接 core 调用同值（转发不断路）；重入幂等。 }
procedure TestEngineOomProtectionOnce;
var
  R1, R2, RDirect: Int32;
begin
  R1 := ApplyEngineOomProtection;
  R2 := ApplyEngineOomProtection;
  CheckEqual(Int64(R1), Int64(R2), 'engine protection once idempotent');
  RDirect := platform_process_set_self_oom_score_adj(-200);
  CheckEqual(Int64(RDirect), Int64(R1), 'engine forwards -200 to core face');
  CheckTrue(platform_process_set_self_oom_score_adj(1001) <> 0,
    'out-of-range score rejected');
end;

{ E-series T-E9：配额经 BuildExecCtx 盖入窄片（0=关不盖入，非零盖入）。 }
procedure TestQuotaOverlayViaBuildExecCtx;
var
  Env: TRuntimeEnv;
  Fat: TToolContext;
  Narrow: TExecCtx;
begin
  Env := TRuntimeEnv.Create;
  try
    Fat := Default(TToolContext);
    Env.SetExecCpuQuotaPct(0);
    Narrow := Env.BuildExecCtx(Fat);
    CheckEqual(Int64(0), Int64(Narrow.ExecCpuQuotaPct), 'quota off stays off');
    Env.SetExecCpuQuotaPct(100);
    Narrow := Env.BuildExecCtx(Fat);
    CheckEqual(Int64(100), Int64(Narrow.ExecCpuQuotaPct), 'quota overlays narrow slice');
  finally
    Env.Free;
  end;
end;

{ R-G10/R-T3：未绑定会话的 Deduct 必须 fail-closed（与 SetBudgetLimits 同形：
  ECore + 'requires BindSession first'），禁止静默返回 False。
  BindSession(nil) 为静默解绑通道（teardown），其后 Deduct 同样拒绝。 }
procedure TestBudgetDeductNilFails;
var
  B: TRuntimeBudget;
  Raised: Boolean;
begin
  B := TRuntimeBudget.Create;
  try
    Raised := False;
    try
      B.Deduct(10, 1);
    except
      on E: ECore do
        Raised := Pos('Deduct requires BindSession first', E.Message) > 0;
    end;
    CheckTrue(Raised, 'unbound deduct raises');
    B.BindSession(nil);
    Raised := False;
    try
      B.Deduct(10, 1);
    except
      on E: ECore do
        Raised := Pos('Deduct requires BindSession first', E.Message) > 0;
    end;
    CheckTrue(Raised, 'nil-bound deduct raises');
  finally
    B.Free;
  end;
end;

{ R-B20：确认门真值表——permission 裁决自身 NeedConfirm 独立生效；
  工具 spec 的 capability NeedsConfirm 仅非 Trusted 时要求确认（契约 §4.7）。 }
procedure TestSubagentNeedsConfirmGate;
begin
  CheckFalse(SubagentNeedsConfirm(False, False, True), 'no need, no spec');
  CheckFalse(SubagentNeedsConfirm(False, True, True),
    'trusted exempts spec capability');
  CheckTrue(SubagentNeedsConfirm(False, True, False),
    'untrusted spec requires confirm');
  CheckTrue(SubagentNeedsConfirm(True, False, True),
    'decision need wins even when trusted');
  CheckTrue(SubagentNeedsConfirm(True, True, True), 'both flags');
  CheckTrue(SubagentNeedsConfirm(True, False, False), 'decision need untrusted');
end;

{ MC1.0：宿主作用域必须包住同步、首段及池续跑，并在原线程恢复 TLS。
  probe provider 只隔离外部 LLM；被测仍是真 TRuntime/turn machine。 }
threadvar
  SegmentScopeMarker: Integer;

type
  TSegmentProbe = class
  public
    Mu: INativeMutex;
    Done: IEvent;
    Rt: TRuntime;
    Enters, Leaves, Calls, DoneCount: Integer;
    WrongContext, RaiseBody, ClearOnDone: Boolean;
    Token: PInteger;
    constructor Create;
    destructor Destroy; override;
  end;

  TSegmentProbeGuard = class(TInterfacedObject)
  private
    FProbe: TSegmentProbe;
    FPrevious: Integer;
  public
    constructor Create(AProbe: TSegmentProbe; AData: Pointer);
    destructor Destroy; override;
  end;

  TSegmentProbeProvider = class(TInterfacedObject, TLLMProvider)
  private
    FProbe: TSegmentProbe;
    FInner: TLLMProvider;
  public
    constructor Create(AProbe: TSegmentProbe);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

constructor TSegmentProbe.Create;
begin
  inherited Create;
  Mu := Mutex;
  Done := Event;
  New(Token);
  Token^ := 7319;
end;

destructor TSegmentProbe.Destroy;
begin
  if Token <> nil then
    Dispose(Token);
  inherited Destroy;
end;

constructor TSegmentProbeGuard.Create(AProbe: TSegmentProbe; AData: Pointer);
begin
  inherited Create;
  FProbe := AProbe;
  FPrevious := SegmentScopeMarker;
  SegmentScopeMarker := 7319;
  FProbe.Mu.Acquire;
  try
    Inc(FProbe.Enters);
    if (AData = nil) or (PInteger(AData)^ <> 7319) then
      FProbe.WrongContext := True;
  finally
    FProbe.Mu.Release;
  end;
end;

destructor TSegmentProbeGuard.Destroy;
begin
  FProbe.Mu.Acquire;
  try
    if SegmentScopeMarker <> 7319 then
      FProbe.WrongContext := True;
    SegmentScopeMarker := FPrevious;
    Inc(FProbe.Leaves);
  finally
    FProbe.Mu.Release;
  end;
  inherited Destroy;
end;

function MakeSegmentProbeScope(AOwner, AData: Pointer): IInterface;
begin
  Result := TSegmentProbeGuard.Create(TSegmentProbe(AOwner), AData);
end;

constructor TSegmentProbeProvider.Create(AProbe: TSegmentProbe);
begin
  inherited Create;
  FProbe := AProbe;
  FInner := TFakeProvider.Create('scope-reply');
end;

procedure TSegmentProbeProvider.SetAPIKey(const Key: string);
begin
  FInner.SetAPIKey(Key);
end;

function TSegmentProbeProvider.APIKey: string;
begin
  Result := FInner.APIKey;
end;

procedure TSegmentProbeProvider.SetKeyEnvName(const AName: string);
begin
  FInner.SetKeyEnvName(AName);
end;

function TSegmentProbeProvider.RefreshAPIKey: Boolean;
begin
  Result := FInner.RefreshAPIKey;
end;

procedure TSegmentProbeProvider.SetBaseURL(const URL: string);
begin
  FInner.SetBaseURL(URL);
end;

function TSegmentProbeProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := FInner.GetModels;
end;

function TSegmentProbeProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  FProbe.Mu.Acquire;
  try
    Inc(FProbe.Calls);
    if SegmentScopeMarker <> 7319 then
      FProbe.WrongContext := True;
  finally
    FProbe.Mu.Release;
  end;
  if FProbe.RaiseBody then
    raise ECore.Create('segment scope provider failure');
  Result := FInner.ChatCompletion(Messages, Tools);
end;

procedure SegmentProbeDone(AData: Pointer);
var
  P: TSegmentProbe;
begin
  P := TSegmentProbe(AData);
  P.Mu.Acquire;
  try
    Inc(P.DoneCount);
    if SegmentScopeMarker <> 7319 then
      P.WrongContext := True;
  finally
    P.Mu.Release;
  end;
  if P.ClearOnDone then
  begin
    { 完成可以发生在首段内；卸作用域不得再解引此处释放的 turn data，
      也不能从已被改装的 runner 读取另一个 leave 回调。 }
    P.Rt.SetTurnSegmentScope(nil, nil, nil);
    Dispose(P.Token);
    P.Token := nil;
  end;
  P.Done.SetEvent;
end;

procedure ProbeWorkerAfterScope(AData: Pointer);
var
  P: TSegmentProbe;
begin
  P := TSegmentProbe(AData);
  if SegmentScopeMarker <> 0 then
  begin
    P.Mu.Acquire;
    try
      P.WrongContext := True;
    finally
      P.Mu.Release;
    end;
  end;
end;

procedure RunSegmentScopeSync(ARaise: Boolean);
var
  P: TSegmentProbe;
  Rt: TRuntime;
  Sess: TSession;
  Raised: Boolean;
begin
  P := TSegmentProbe.Create;
  Rt := TRuntime.Create;
  Sess := TSession.Create('segment-scope-sync');
  try
    P.RaiseBody := ARaise;
    Rt.BindSession(Sess, False);
    Rt.SetProvider(TSegmentProbeProvider.Create(P));
    Rt.SetTurnSegmentScope(@MakeSegmentProbeScope, P, P.Token);
    SegmentScopeMarker := 42;
    Raised := False;
    try
      Rt.RunTurnText('scope sync');
    except
      on E: TObject do
        Raised := True;
    end;
    CheckTrue(Raised = ARaise, 'sync provider failure keeps error semantics');
    CheckEqual(1, P.Calls, 'real runtime called provider once');
    CheckEqual(1, P.Enters, 'sync enters scope once');
    CheckEqual(1, P.Leaves, 'sync leaves scope once');
    CheckEqual(42, SegmentScopeMarker, 'sync restores prior thread context');
    CheckFalse(P.WrongContext, 'provider executes inside its scope');
  finally
    Rt.Free;
    Sess.Free;
    P.Free;
    SegmentScopeMarker := 0;
  end;
end;

procedure TestSegmentScopeSync;
begin
  RunSegmentScopeSync(False);
end;

procedure TestSegmentScopeSyncFailure;
begin
  RunSegmentScopeSync(True);
end;

procedure RunSegmentScopeAsync(AImmediateFailure: Boolean);
var
  P: TSegmentProbe;
  Rt: TRuntime;
  Sess: TSession;
  Pool: IThreadPool;
  Pump: ILLMPumpSubmit;
  I, Turns: Integer;
begin
  P := TSegmentProbe.Create;
  Rt := TRuntime.Create;
  Sess := TSession.Create('segment-scope-async');
  Pool := ThreadPool(1);
  try
    P.Rt := Rt;
    P.RaiseBody := AImmediateFailure;
    P.ClearOnDone := AImmediateFailure;
    Rt.BindSession(Sess, False);
    Rt.SetProvider(TSegmentProbeProvider.Create(P));
    Pump := TGatProbePump.Create(Pool);
    Rt.SetTurnSegmentScope(@MakeSegmentProbeScope, P, P.Token);
    Turns := 2;
    if AImmediateFailure then
      Turns := 1;
    SegmentScopeMarker := 42;
    for I := 1 to Turns do
    begin
      P.Done.Reset;
      CheckTrue(Rt.RunTurnMachine('scope async', Pump, Pool,
        @SegmentProbeDone, P), 'async machine accepted');
      CheckEqual(42, SegmentScopeMarker, 'first segment restores caller context');
      CheckTrue(P.Done.WaitTimeout(Int64(5000000000)), 'done within bound');
      CheckTrue(Pool.WaitAllTimeout(5000000000), 'continuations and scopes drain');
    end;
    Pool.SubmitDirect(P, @ProbeWorkerAfterScope);
    CheckTrue(Pool.WaitAllTimeout(5000000000), 'same worker reused after scope');
    CheckEqual(Turns, P.Calls, 'provider called once per turn');
    CheckEqual(Turns, P.DoneCount, 'one terminal callback per turn');
    CheckTrue(P.Enters >= Turns, 'first segments have scopes');
    if not AImmediateFailure then
      CheckTrue(P.Enters > Turns, 'real pool continuations have scopes');
    CheckEqual(P.Enters, P.Leaves, 'all segment scopes released');
    CheckFalse(P.WrongContext, 'provider/done route correctly and worker TLS restored');
  finally
    Pool.WaitAllTimeout(5000000000);
    Pool.Shutdown;
    Rt.Free;
    Sess.Free;
    P.Free;
    SegmentScopeMarker := 0;
  end;
end;

procedure TestSegmentScopeAsync;
begin
  RunSegmentScopeAsync(False);
end;

procedure TestSegmentScopeImmediateDone;
begin
  RunSegmentScopeAsync(True);
end;

begin
  T := TTestSuite.Create('steer');
  T.Test('box fifo order', @TestBoxOrder);
  T.Test('box cap drops oldest', @TestBoxCapDrop);
  T.Test('clear resets dropped', @TestClearResetsDropped);
  T.Test('target strings', @TestTargetStr);
  T.Test('drain records message', @TestDrainToSession);
  T.Test('blank steer rejected', @TestBlankRejected);
  T.Test('stNext queues', @TestNextQueues);
  T.Test('mid-turn redirect re-infers', @TestMidTurnRedirect);
  T.Test('cancel preserves steer', @TestCancelPreserves);
  T.Test('R-B82 cancel keeps partial output', @TestCancelKeepsPartialOutput);
  T.Test('MC3 activity live snapshot', @TestActivityLiveSnapshot);
  T.Test('K2 host small interfaces', @TestK2HostSmallInterfaces);
  T.Test('K2.3 bounded parity', @TestK23BoundedParity);
  T.Test('narrow surface ports (8+5)', @TestNarrowSurfacePorts);
  T.Test('turn allowed gate surface (H-E)', @TestTurnAllowedGate);
  T.Test('segment scope sync (MC1.0)', @TestSegmentScopeSync);
  T.Test('segment scope sync failure (MC1.0)', @TestSegmentScopeSyncFailure);
  T.Test('segment scope async reuse (MC1.0)', @TestSegmentScopeAsync);
  T.Test('segment scope immediate done (MC1.0)', @TestSegmentScopeImmediateDone);
  T.Test('L6 BuildExecCtx overlays limits', @TestBuildExecCtxOverlaysLimits);
  T.Test('E sandbox default opportunistic', @TestSandboxDefaultOpportunistic);
  T.Test('E engine oom protection once', @TestEngineOomProtectionOnce);
  T.Test('E quota overlay via BuildExecCtx', @TestQuotaOverlayViaBuildExecCtx);
  T.Test('budget deduct nil fails closed (R-G10)', @TestBudgetDeductNilFails);
  T.Test('R-B20 needs-confirm gate', @TestSubagentNeedsConfirmGate);
  if not T.Run then
  begin
    CleanupTempPaths;
    Halt(1);
  end;
  CleanupTempPaths;
end.
