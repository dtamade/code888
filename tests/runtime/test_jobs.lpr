program test_jobs;

{**
 * Wave 2 刀 7 后台任务门测（runtime 模块）。
 * start/wait/promote/cancel + 完成回注事件轨（D32）+ turn 轮次边界
 * 自动回注 + 前台/后台分流键严格判定。
 * 对照 opencode BackgroundJob（借状态机，拒内存态结果）。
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
  nextpas.core.json.types,
  nextpas.core.sync,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.time,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.subagent,
  code888.runtime.steer,
  code888.runtime.jobs,
  code888.runtime.breakpoint,
  code888.protocol.types,
  code888.runtime.sched,
  code888.hooks,
  code888.runtime.turn,
  code888.tools,
  code888.tools.base,
  code888.workspace.permission;

{$I subagent_fake.inc}

var
  T: TTestSuite;

{ ── 注册表直驱 ──────────────────────────────────────────────────────────── }

procedure MakeJobs(AMode: TFakeMode; out H: TFakeSubHost;
  out HostRef: ISubagentHost; out G: TTeamIdGen;
  out R: TSubagentRegistry; out Reg: TJobRegistry; out Sess: TSession;
  const ASessId: string);
begin
  H := MakeHost(AMode);
  HostRef := H;
  G := nil;
  R := MakeReg(G);
  Reg := TJobRegistry.Create(H, R);
  Sess := TSession.Create(ASessId);
end;

procedure FreeJobs(var H: TFakeSubHost; var G: TTeamIdGen;
  var R: TSubagentRegistry; var Reg: TJobRegistry; var Sess: TSession);
begin
  Reg.Free;
  Sess.Free;
  R.Free;
  G.Free;
  H := nil;
end;

function HasEventKind(ASess: TSession; const AKind: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = AKind then
      Exit(True);
end;

function EventPayloadWith(ASess: TSession; const AKind,
  ANeedle: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to ASess.EventCount - 1 do
    if (ASess.GetEvent(I).Kind = AKind) and
      (Pos(ANeedle, string(ASess.GetEvent(I).Payload)) > 0) then
      Exit(True);
end;

procedure TestInputWantsBackground;
begin
  CheckTrue(InputWantsBackground('{"prompt":"x","background":true}'),
    'true bool');
  CheckFalse(InputWantsBackground('{"prompt":"x"}'), 'missing');
  CheckFalse(InputWantsBackground('{"prompt":"x","background":"yes"}'),
    'string no');
  CheckFalse(InputWantsBackground('{"prompt":"x","background":1}'),
    'int no');
  CheckFalse(InputWantsBackground('{"prompt":"x","background":false}'),
    'false');
  CheckFalse(InputWantsBackground('garbage'), 'garbage');
  CheckEqual('job job7 started in background; its result will be delivered automatically',
    JobStartedText('job7'), 'receipt text');
end;

procedure TestJobStart;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err: string;
  St: TJobState;
  OutTxt: string;
  Ok: Boolean;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-start');
  { 确定性时序固定：fmEcho 零延迟时 worker 可能在 JobById 轮询前
    已回填 Done（Spawn 异步提交，主线程尾只剩数组装配+事件落轨，
    微秒级窗口； sweep 高负载下曾单发 'running' 红）。
    300ms 持有使轮询时刻必见 Running（仓内先例见 test_team.lpr
    TestTeamParallel），WaitJob(-1) 无限等待不受影响。 }
  H.SleepForMs := 300;
  try
    CheckTrue(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't0', Id,
      Err), 'start ok');
    CheckEqual('job1', Id, 'first id');
    CheckEqual(Int64(1), Int64(Reg.JobCount), 'count 1');
    CheckTrue(Reg.JobById(Id, St) and (St = jsRunning), 'running');
    CheckTrue(HasEventKind(Sess, EK_JOB_STARTED), 'started event');
    CheckTrue(EventPayloadWith(Sess, EK_JOB_STARTED, 'echo job'),
      'started carries prompt');
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    CheckTrue(Ok and (Pos('out-A', OutTxt) > 0), 'echo output');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobWait;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-wait');
  try
    CheckTrue(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't0', Id,
      Err), 'start');
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    CheckTrue(Ok, 'ok');
    CheckTrue(Reg.JobById(Id, St) and (St = jsDone), 'done');
    CheckTrue(HasEventKind(Sess, EK_JOB_FINISHED), 'finished event');
    CheckTrue(EventPayloadWith(Sess, EK_JOB_FINISHED, 'out-A'),
      'finished carries output');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobWaitTimeout;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
begin
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-timeout');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated"}', [], Sess, 't0', Id,
      Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckFalse(Reg.WaitJob(Id, Sess, 't1', 80, OutTxt, Ok), 'timeout');
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id, Sess, 't2', 10000, OutTxt, Ok), 'done');
    CheckTrue(Ok, 'ok');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobCancel;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-cancel');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated"}', [], Sess, 't0', Id,
      Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckTrue(Reg.CancelJob(Id), 'cancel ok');
    CheckFalse(Reg.CancelJob('jobzzz'), 'unknown false');
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    CheckFalse(Ok, 'not ok');
    CheckTrue(Reg.JobById(Id, St) and (St = jsCancelled), 'cancelled');
    CheckEqual(code888.runtime.subagent.SubagentCancelledText, OutTxt, 'cancel text single-source');
    CheckTrue(EventPayloadWith(Sess, EK_JOB_FINISHED, 'cancelled'),
      'finished marks cancelled');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobPromote;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-promote');
  try
    CheckTrue(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't0', Id,
      Err), 'start');
    CheckTrue(Reg.PromoteJob(Id, Sess, 't1', OutTxt, Ok), 'promote');
    CheckTrue(Ok and (Pos('out-A', OutTxt) > 0), 'full output');
    CheckFalse(Reg.PromoteJob('jobzzz', Sess, 't1', OutTxt, Ok),
      'unknown false');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobDrain;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id1, Id2, Err, OutTxt: string;
  Ok: Boolean;
  Msg: TMessage;
  TRs: TToolResultArray;
  St: TJobState;
  T0: UInt64;

  function PollDone(const AId: string): Boolean;
  begin
    T0 := GetTickCount64;
    repeat
      if Reg.JobById(AId, St) and (St <> jsRunning) then
        Exit(True);
      SleepMs(10);
    until GetTickCount64 - T0 > 5000;
    Result := False;
  end;

begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-drain');
  try
    CheckTrue(Reg.StartJob('{"prompt":"echo one"}', [], Sess, 't0', Id1,
      Err), 'start 1');
    CheckTrue(Reg.StartJob('{"prompt":"echo two"}', [], Sess, 't0', Id2,
      Err), 'start 2');
    CheckTrue(Reg.WaitJob(Id1, Sess, 't1', -1, OutTxt, Ok), 'wait 1');
    CheckTrue(Reg.WaitJob(Id2, Sess, 't1', -1, OutTxt, Ok), 'wait 2');
    { Wait 已落轨：Drain 无新完成 }
    CheckFalse(Reg.DrainFinished(Sess, 't2', Msg), 'drained once');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-drain2');
  try
    CheckTrue(Reg.StartJob('{"prompt":"echo one"}', [], Sess, 't0', Id1,
      Err), 'start 1');
    CheckTrue(Reg.StartJob('{"prompt":"echo two"}', [], Sess, 't0', Id2,
      Err), 'start 2');
    { 不经 Wait：Drain 回收并落轨（先无记录轮询等 Id2 完成） }
    CheckTrue(Reg.PromoteJob(Id1, Sess, 't1', OutTxt, Ok), 'promote 1');
    CheckTrue(PollDone(Id2), 'job2 done');
    CheckTrue(Reg.DrainFinished(Sess, 't2', Msg), 'drain new');
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'tool role');
    TRs := CollectToolResults(Msg);
    CheckEqual(Int64(1), Int64(Length(TRs)), 'one part');
    CheckEqual('job:' + Id2, TRs[0].Id, 'synthetic id');
    CheckFalse(Reg.DrainFinished(Sess, 't3', Msg), 'once only');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobTableFull;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  St: TJobState;
  I: Integer;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-full');
  try
    for I := 1 to kJobMaxJobs do
      CheckTrue(Reg.StartJob('{"prompt":"echo ' + IntToStr(I) + '"}', [],
        Sess, 't0', Id, Err), 'fill');
    CheckFalse(Reg.StartJob('{"prompt":"echo x"}', [], Sess, 't0', Id,
      Err), 'full rejected');
    CheckEqual('job table full', Err, 'fail visible');
    { 落轨一个即腾位：最旧已记录项被淘汰 }
    CheckTrue(Reg.WaitJob('job1', Sess, 't1', -1, OutTxt, Ok), 'wait 1');
    CheckTrue(Reg.StartJob('{"prompt":"echo y"}', [], Sess, 't2', Id,
      Err), 'room after record');
    CheckEqual(Int64(kJobMaxJobs), Int64(Reg.JobCount), 'capped');
    CheckFalse(Reg.JobById('job1', St), 'oldest evicted');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobUnknown;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id: string;
  St: TJobState;
  Msg: TMessage;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-unknown');
  try
    CheckFalse(Reg.JobAt(0, Id, St), 'empty at');
    CheckFalse(Reg.JobAt(-1, Id, St), 'neg at');
    CheckFalse(Reg.JobById('jobzzz', St), 'unknown id');
    CheckFalse(Reg.DrainFinished(Sess, 't0', Msg), 'empty drain');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ ── E2 后台接线 ─────────────────────────────────────────────────────────── }

procedure TestJobGateSlotPerStart;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Gate: TSchedGate;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  R_, Q_, P_: Integer;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-gate');
  Gate := TSchedGate.Create(DefaultSchedLimits);
  try
    Reg.SetSchedGate(Gate);
    CheckTrue(Reg.StartJob('{"prompt":"echo a"}', [], Sess, 't0', Id,
      Err), 'start a');
    Gate.Snapshot(R_, Q_, P_);
    CheckEqual(Int64(1), Int64(R_), 'one slot held');
    { 完成落轨即释席位：WaitJob 落轨后门计数归零 }
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    Gate.Snapshot(R_, Q_, P_);
    CheckEqual(Int64(0), Int64(R_), 'slot released on record');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    Gate.Free;
    ClearTools;
  end;
end;

procedure TestJobGateFullRejectsNamed;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Gate: TSchedGate;
  L: TSchedLimits;
  Id, Err: string;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-gate-full');
  L := DefaultSchedLimits;
  L.AgentCaps.MaxRunning := 1;
  L.AgentCaps.MaxQueued := 0;
  Gate := TSchedGate.Create(L);
  try
    Reg.SetSchedGate(Gate);
    CheckTrue(Reg.StartJob('{"prompt":"echo a"}', [], Sess, 't0', Id,
      Err), 'first');
    CheckFalse(Reg.StartJob('{"prompt":"echo b"}', [], Sess, 't0', Id,
      Err), 'gate full rejects');
    CheckTrue(Pos('agent', Err) > 0, 'reject names agent lane');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    Gate.Free;
    ClearTools;
  end;
end;

procedure TestJobTableAndGateDistinct;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err: string;
  I: Integer;
begin
  { 表满与门满是两道独立拒绝：表 8 项全运行中（门默认 8 位全占），
    第 9 个先撞表满（而非门满），错误具名 job table full。 }
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-two-gates');
  try
    for I := 1 to kJobMaxJobs do
      CheckTrue(Reg.StartJob('{"prompt":"echo ' + IntToStr(I) + '"}', [],
        Sess, 't0', Id, Err), 'fill');
    CheckFalse(Reg.StartJob('{"prompt":"echo x"}', [], Sess, 't0', Id,
      Err), 'ninth rejected');
    CheckEqual('job table full', Err, 'table gate named');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

procedure TestJobSharedGateAcrossRegistries;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  RegA, RegB: TJobRegistry;
  Sess: TSession;
  Gate: TSchedGate;
  L: TSchedLimits;
  Id, Err: string;
  R_, Q_, P_: Integer;
begin
  { 双注册表共用一门：各起 1 个后台即 agent 通道见 2 个运行。
    per-registry 表拦不住跨会话，共享门收敛。 }
  MakeJobs(fmEcho, H, HostRef, G, R, RegA, Sess, 'job-shared');
  RegB := nil;
  L := DefaultSchedLimits;
  L.AgentCaps.MaxRunning := 2;
  L.AgentCaps.MaxQueued := 0;
  Gate := TSchedGate.Create(L);
  try
    RegB := TJobRegistry.Create(H, R);
    RegA.SetSchedGate(Gate);
    RegB.SetSchedGate(Gate);
    CheckTrue(RegA.StartJob('{"prompt":"echo a"}', [], Sess, 't0', Id,
      Err), 'regA start');
    CheckTrue(RegB.StartJob('{"prompt":"echo b"}', [], Sess, 't0', Id,
      Err), 'regB start');
    Gate.SnapshotChannel(scAgent, R_, Q_, P_);
    CheckEqual(Int64(2), Int64(R_), 'shared gate sees both');
    CheckFalse(RegA.StartJob('{"prompt":"echo c"}', [], Sess, 't0', Id,
      Err), 'third rejects');
    CheckTrue(Pos('agent', Err) > 0, 'reject names agent lane');
  finally
    if RegB <> nil then
      RegB.Free;
    FreeJobs(H, G, R, RegA, Sess);
    Gate.Free;
    ClearTools;
  end;
end;

procedure TestJobOutputTrunc;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  I: Integer;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-trunc');
  try
    H.LongEcho := '';
    for I := 1 to kJobEventMaxChars + 100 do
      H.LongEcho := H.LongEcho + 'x';
    CheckTrue(Reg.StartJob('{"prompt":"long"}', [], Sess, 't0', Id,
      Err), 'start');
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    CheckEqual(Int64(kJobEventMaxChars + 100), Int64(Length(OutTxt)),
      'api full');
    CheckTrue(EventPayloadWith(Sess, EK_JOB_FINISHED, '...[truncated]'),
      'trail capped');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ ── turn 接线 ───────────────────────────────────────────────────────────── }

{ E3 文件 lane turn 接线探针（前置声明；实现在 turn 辅助段后，
  复用 HasToolRole/JobsConfirmHandler/ForceDirectories 既有单源）。 }
procedure TestTurnFileLaneRead; forward;

{ T-5：临时目录登记（同 T-1..T-4 单源纪律）。file-lane 夹具目录此前从不删除
  ——实测单跑残留 1 个；只清本进程登记过的路径。
  根路径经 GetTempDir（TMPDIR 优先，共享 /tmp 满时门测仍可跑）。 }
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
  TFileLaneProvider = class(TInterfacedObject, TLLMProvider)
  public
    CallCount: Integer;
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

constructor TFileLaneProvider.Create;
begin
  inherited Create;
  CallCount := 0;
end;

procedure TFileLaneProvider.SetAPIKey(const Key: string);
begin
end;

function TFileLaneProvider.APIKey: string;
begin
  Result := '';
end;

procedure TFileLaneProvider.SetKeyEnvName(const AName: string);
begin
end;

function TFileLaneProvider.RefreshAPIKey: Boolean;
begin
  Result := True;
end;

procedure TFileLaneProvider.SetBaseURL(const URL: string);
begin
end;

function TFileLaneProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  HasTool: Boolean;
  I: Integer;
begin
  Inc(CallCount);
  HasTool := False;
  for I := 0 to High(Messages) do
    if Messages[I].Role = mrTool then
    begin
      HasTool := True;
      Break;
    end;
  if HasTool then
    D := TextDeltas('file-lane-done')
  else
  begin
    SetLength(D, 3);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_read';
    D[0].ToolName := TOOL_READFILE;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_read';
    D[1].ToolInput := TOwnedJson('{"path":"lane.txt"}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkMessageEnd;
    D[2].FinishReason := frToolCalls;
    D[2].Done := True;
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TFileLaneProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

procedure SetupFileLaneTurn(Rt: TRuntime; Prov: TFileLaneProvider; const ARoot: string);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  F: TextFile;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase3');
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := ARoot;
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := ARoot;
  Rt.Assembly.SetToolContext(ToolCtx);
  Rt.SetProvider(Prov);
  AssignFile(F, ARoot + '/lane.txt');
  Rewrite(F);
  WriteLn(F, 'lane-content');
  CloseFile(F);
end;

{ E3 文件 lane turn 接线实现在 TestTurnBackgroundSerial 之后（复用
  HasToolRole/JobsConfirmHandler/ForceDirectories 既有单源）。 }

type
  TJobsTurnProvider = class(TInterfacedObject, TLLMProvider)
  private
    FMu: INativeMutex;
  public
    CallCount: Integer;
    GatedMember: Boolean;
    FgFirst: Boolean;
    PostToolText: string;
    Entered: IEvent;
    ReleaseEv: IEvent;
    SawJobOut: Boolean;
    constructor Create;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

constructor TJobsTurnProvider.Create;
begin
  inherited Create;
  FMu := Mutex;
  PostToolText := 'turn done';
  Entered := Event(True);
  ReleaseEv := Event(True);
end;

procedure TJobsTurnProvider.SetAPIKey(const Key: string);
begin
end;

function TJobsTurnProvider.APIKey: string;
begin
  Result := '';
end;

procedure TJobsTurnProvider.SetKeyEnvName(const AName: string);
begin
end;

function TJobsTurnProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TJobsTurnProvider.SetBaseURL(const URL: string);
begin
end;

function HasJobPart(const AMsgs: array of TMessage): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  for I := 0 to High(AMsgs) do
    for J := 0 to High(AMsgs[I].Parts) do
      if (AMsgs[I].Parts[J].Kind = pkToolResult) and
        (Pos('job:', AMsgs[I].Parts[J].ToolResult.Id) = 1) then
        Exit(True);
end;

function HasToolRole(const AMsgs: array of TMessage): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(AMsgs) do
    if AMsgs[I].Role = mrTool then
      Exit(True);
end;

function TJobsTurnProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
begin
  FMu.Acquire;
  try
    Inc(CallCount);
  finally
    FMu.Release;
  end;
  if HasJobPart(Messages) then
  begin
    SawJobOut := True;
    D := TextDeltas('saw-job');
  end
  else if MsgsContain(Messages, 'bg-task') then
  begin
    if GatedMember then
    begin
      Entered.SetEvent;
      ReleaseEv.Wait;
    end;
    D := TextDeltas('bg-out');
  end
  else if HasToolRole(Messages) then
    D := TextDeltas(PostToolText)
  else
  begin
    { 首轮：单 run_agent（FgFirst=前台Or后台键） }
    SetLength(D, 3);
    D[0] := EmptyStreamDelta;
    D[0].Kind := sdkToolUseStart;
    D[0].ToolId := 'call_bg';
    D[0].ToolName := TOOL_RUN_AGENT;
    D[0].ToolIndex := 0;
    D[1] := EmptyStreamDelta;
    D[1].Kind := sdkToolUseEnd;
    D[1].ToolId := 'call_bg';
    if FgFirst then
      D[1].ToolInput := TOwnedJson('{"prompt":"bg-task"}')
    else
      D[1].ToolInput := TOwnedJson(
        '{"prompt":"bg-task","background":true}');
    D[2] := EmptyStreamDelta;
    D[2].Kind := sdkMessageEnd;
    D[2].FinishReason := frToolCalls;
    D[2].Done := True;
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TJobsTurnProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

var
  JobsConfirmCount: Integer;
  BpConfirmCalls: Integer;
  BpConfirmName: string;
  BpConfirmReason: string;
  BpApproveValue: Boolean;

function JobsConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(JobsConfirmCount);
  AApproved := True;
  AFeedback := '';
  AAlways := False;
  Result := True;
end;

{ P3-bp-wire 接线探针：命中走 '__breakpoint__:' 人工门（与常规确认区分）。 }
function BpConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(BpConfirmCalls);
  BpConfirmName := AToolName;
  BpConfirmReason := AReason;
  AApproved := BpApproveValue;
  AFeedback := '';
  AAlways := False;
  Result := True;
end;

function SessionToolText(ASess: TSession): string;
var
  I, J: Integer;
  TRs: TToolResultArray;
begin
  Result := '';
  for I := 0 to ASess.MessageCount - 1 do
  begin
    TRs := CollectToolResults(ASess.GetMessage(I));
    for J := 0 to High(TRs) do
      Result := Result + '|' + TRs[J].Text + '|' + TRs[J].Error;
  end;
end;

procedure SetupJobsTurn(Rt: TRuntime; Prov: TJobsTurnProvider);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase3');
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := GetTempDir;
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := GetTempDir;
  Rt.Assembly.SetToolContext(ToolCtx);
  Rt.SetProvider(Prov);
  JobsConfirmCount := 0;
  Rt.Assembly.SetConfirmCallback(@JobsConfirmHandler);
end;

function WaitJobDone(Rt: TRuntime; const AId: string;
  ATimeoutMs: Int64): Boolean;
var
  T0: UInt64;
  St: TJobState;
  Id: string;
  Ord_: Integer;
begin
  T0 := GetTickCount64;
  repeat
    if Rt.Jobs.At(0, Id, Ord_) and (Id = AId) then
    begin
      St := TJobState(Ord_);
      if St <> jsRunning then
        Exit(True);
    end;
    SleepMs(20);
  until GetTickCount64 - T0 > UInt64(ATimeoutMs);
  Result := False;
end;

procedure TestTurnBackground;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJobsTurnProvider;
  Msg: TMessage;
  S: string;
  Id: string;
  Ord_: Integer;
  I: Integer;
begin
  Sess := TSession.Create('jobs-turn');
  Rt := TRuntime.Create;
  try
    Prov := TJobsTurnProvider.Create;
    SetupJobsTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('go bg');
    { 回执在首轮 tool 消息中 }
    Msg := Sess.GetMessage(2);
    S := '';
    for I := 0 to High(CollectToolResults(Msg)) do
      S := S + '|' + CollectToolResults(Msg)[I].Text;
    CheckTrue(Pos('started in background', S) > 0, 'receipt');
    CheckTrue(Rt.Jobs.At(0, Id, Ord_), 'job listed');
    CheckTrue(WaitJobDone(Rt, Id, 5000), 'job done');
    { 下轮首轮推理前回注 }
    Rt.RunTurnText('nudge');
    CheckTrue(Prov.SawJobOut, 'result delivered');
    CheckTrue(HasEventKind(Sess, EK_JOB_STARTED), 'started trail');
    CheckTrue(HasEventKind(Sess, EK_JOB_FINISHED), 'finished trail');
    CheckTrue(Rt.Subagents.Count >= 1, 'member registered');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestTurnBackgroundSerial;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJobsTurnProvider;
  Msg: TMessage;
  S: string;
  I: Integer;
  TRs: TToolResultArray;
begin
  Sess := TSession.Create('jobs-serial');
  Rt := TRuntime.Create;
  try
    Prov := TJobsTurnProvider.Create;
    Prov.FgFirst := True;
    SetupJobsTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('go fg');
    { 无 background 键 → 前台串行：结果直达，无回执 }
    Msg := Sess.GetMessage(2);
    S := '';
    TRs := CollectToolResults(Msg);
    for I := 0 to High(TRs) do
      S := S + '|' + TRs[I].Text;
    CheckTrue(Pos('bg-out', S) > 0, 'serial result');
    CheckFalse(Pos('started in background', S) > 0, 'no receipt');
    CheckEqual(Int64(0), Int64(Rt.Jobs.Count), 'no jobs');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ E3 文件 lane turn 接线实现（_helpers 已就绪：HasToolRole 等既有单源） }
procedure TestTurnFileLaneRead;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TFileLaneProvider;
  Root: string;
  Msg: TMessage;
  S: string;
  I, M: Integer;
  TRs: TToolResultArray;
  R_, Q_, P_: Integer;
begin
  Root := TrackTempPath(PathJoin2(GetTempDir, 'code888-filelane-' +
    IntToStr(GetTickCount64 mod 1000000) + '-' + IntToStr(GetTickCount64)));
  ForceDirectories(Root);
  Sess := TSession.Create('file-lane');
  Rt := TRuntime.Create;
  try
    Prov := TFileLaneProvider.Create;
    SetupFileLaneTurn(Rt, Prov, Root);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('read lane');
    { 扫描全部消息的 tool 结果（turn 落多条消息，不假设下标） }
    S := '';
    for M := 0 to Sess.MessageCount - 1 do
    begin
      Msg := Sess.GetMessage(M);
      TRs := CollectToolResults(Msg);
      for I := 0 to High(TRs) do
        S := S + '|' + TRs[I].Text;
    end;
    CheckTrue(Pos('lane-content', S) > 0, 'read through dual gate');
    { 通道位与路径锁均归还（无残留） }
    SharedSchedGate.SnapshotChannel(scFile, R_, Q_, P_);
    CheckEqual(Int64(0), Int64(R_), 'file lane drained');
    CheckTrue(Prov.CallCount >= 2, 'reinfer after tool');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestTurnCancelJob;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJobsTurnProvider;
  Id: string;
  Ord_: Integer;
  OutTxt: string;
  Ok: Boolean;
  St: TJobState;
begin
  Sess := TSession.Create('jobs-canceljob');
  Rt := TRuntime.Create;
  try
    Prov := TJobsTurnProvider.Create;
    Prov.GatedMember := True;
    Prov.PostToolText := 'turn waiting';
    SetupJobsTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('go gated');
    CheckTrue(Rt.Jobs.At(0, Id, Ord_), 'job listed');
    CheckTrue(Prov.Entered.WaitTimeout(5000000000), 'member entered');
    CheckTrue(Rt.Jobs.Cancel(Id), 'cancel api');
    Prov.ReleaseEv.SetEvent;
    CheckTrue(Rt.Jobs.Wait(Id, -1, OutTxt, Ok), 'wait');
    CheckFalse(Ok, 'not ok');
    CheckEqual(code888.runtime.subagent.SubagentCancelledText, OutTxt, 'cancel text single-source');
    CheckTrue(HasEventKind(Sess, EK_JOB_FINISHED), 'finished trail');
    St := jsRunning;
    CheckTrue(Rt.Jobs.At(0, Id, Ord_), 'still listed');
    St := TJobState(Ord_);
    CheckEqual(Ord(jsCancelled), Ord(St), 'cancelled state');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

{ K6.4：启动前校验——非法工作流在建 team 前拒绝（无 worker、无落轨） }
procedure TestK64ValidateRejects;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err: string;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-k64');
  try
    CheckFalse(JobValidateInput('not-json', Err), 'bad json false');
    CheckTrue(Pos('object', Err) > 0, 'named reason');
    CheckFalse(JobValidateInput('{"background":true}', Err), 'no prompt false');
    CheckTrue(Pos('prompt', Err) > 0, 'prompt named');
    CheckFalse(JobValidateInput('{"prompt":"  "}', Err), 'blank false');
    CheckFalse(Reg.StartJob('{"prompt":""}', [], Sess, 't0', Id, Err),
      'empty prompt refused');
    CheckEqual('', Id, 'no id issued');
    CheckTrue(Pos('prompt', Err) > 0, 'refusal named');
    CheckEqual(0, Reg.JobCount, 'no worker spawned');
    CheckFalse(HasEventKind(Sess, EK_JOB_STARTED), 'no trail on refusal');
    CheckTrue(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't0', Id,
      Err), 'valid starts');
    CheckEqual('job1', Id, 'valid id');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ P2-125：输入校验文面单源直测（五纯函数，JobValidateInput 三腿 + StartJob
  表满双腿 + 落子失败一腿生产同调：纯函数同参确定 + 字面全串五钉住 +
  真路校验三腿等值；改词即六处生产 + 本腿同红） }
procedure TestJobInputCheckSingleSource;
var
  Err: string;
begin
  CheckEqual(JobInputMustBeObjectText,
    JobInputMustBeObjectText,
    'input-object wrapper deterministic');
  CheckEqual('job input must be an object',
    JobInputMustBeObjectText, 'input-object leg pinned');
  CheckEqual('job missing required field: prompt',
    JobMissingPromptText, 'missing-prompt leg pinned');
  CheckEqual('job prompt must not be empty',
    JobPromptEmptyText, 'prompt-empty leg pinned');
  CheckEqual('job table full',
    JobTableFullText, 'table-full leg pinned');
  CheckEqual('job spawn failed',
    JobSpawnFailedText, 'spawn-failed leg pinned');
  CheckFalse(JobValidateInput('not-json', Err), 'bad json false');
  CheckEqual(JobInputMustBeObjectText, Err, 'true-path input-object leg equal');
  CheckFalse(JobValidateInput('{"background":true}', Err), 'no prompt false');
  CheckEqual(JobMissingPromptText, Err, 'true-path missing-prompt leg equal');
  CheckFalse(JobValidateInput('{"prompt":"  "}', Err), 'blank false');
  CheckEqual(JobPromptEmptyText, Err, 'true-path prompt-empty leg equal');
end;

{ D 章 T4：后台门拒绝即落 sched_shed 审计（具名 + agent 通道载荷） }
procedure TestJobGateShedAudited;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Gate: TSchedGate;
  L: TSchedLimits;
  Id, Err, Reason: string;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-sched-shed');
  L := DefaultSchedLimits;
  Gate := TSchedGate.Create(L);
  try
    Reg.SetSchedGate(Gate);
    CheckEqual(Ord(sdRun), Ord(Gate.TryEnter(scAgent, 8, Reason)),
      'agent lane full');
    CheckFalse(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't0', Id,
      Err), 'gate refusal');
    CheckEqual('', Id, 'no id issued');
    CheckTrue(Err <> '', 'refusal named');
    CheckTrue(Pos('agent', Err) > 0, 'refusal names agent lane');
    CheckTrue(HasEventKind(Sess, EK_SCHED_SHED), 'shed audited');
    CheckTrue(EventPayloadWith(Sess, EK_SCHED_SHED, 'agent'),
      'shed channel agent');
    CheckTrue(EventPayloadWith(Sess, EK_SCHED_SHED, '"waitMs":0'),
      'shed carries waitMs zero');
    CheckFalse(HasEventKind(Sess, EK_JOB_STARTED), 'no job trail');
    Gate.Leave(scAgent, 8);
    CheckTrue(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't1', Id,
      Err), 'starts after drain');
  finally
    { 先释注册表再释门（jobs 析构归还席位，门须存活；见 TJobRegistry 注记） }
    FreeJobs(H, G, R, Reg, Sess);
    Gate.Free;
    ClearTools;
  end;
end;

{ K6.4：journal 可重放——完成项 DrainFinished 合成 tool 消息（job: 命名空间），
  调用方 RecordMessage 后消息轨可查；Rhai 引擎明确后继 }
procedure TestK64JournalReplay;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  Msg: TMessage;
  Found: Boolean;
  I, Tries: Integer;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-k64r');
  try
    CheckTrue(Reg.StartJob('{"prompt":"echo job"}', [], Sess, 't0', Id,
      Err), 'start ok');
    { 不经 WaitJob（其已落轨）：轮询 Drain 直到回注（echo 成员毫秒级） }
    Tries := 0;
    while (not Reg.DrainFinished(Sess, 't2', Msg)) and (Tries < 200) do
    begin
      SleepMs(10);
      Inc(Tries);
    end;
    CheckTrue(Tries < 200, 'drain replays');
    Sess.RecordMessage(Msg, 'test');
    Found := False;
    for I := 0 to Sess.MessageCount - 1 do
      if (Length(Sess.GetMessage(I).Parts) > 0) and
        (Pos('job:', Sess.GetMessage(I).Parts[0].ToolResult.Id) = 1) then
        Found := True;
    CheckTrue(Found, 'replayed tool result on track');
    CheckTrue(HasEventKind(Sess, EK_JOB_FINISHED), 'finished trail kept');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ R-G26 Terminal 恰一次 / Progress 可丢：运行中 Drain 即 False（进度可丢），
  完成项 Drain 恰一次（幂等 RecordLocked），Wait 已落轨后 Drain 即 False。 }
procedure TestJobsDrainTerminalOnce;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  Msg: TMessage;
  St: TJobState;
begin
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-terminal-once');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated"}', [], Sess, 't0', Id, Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckFalse(Reg.DrainFinished(Sess, 't-progress', Msg), 'progress droppable');
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait terminal');
    CheckTrue(Reg.JobById(Id, St) and (St <> jsRunning), 'terminal reached');
    CheckFalse(Reg.DrainFinished(Sess, 't2', Msg), 'terminal exactly once');
    CheckFalse(Reg.DrainFinished(Sess, 't3', Msg), 'second drain stays false');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ M-P2L1 心跳纯函数：running 即 +1，终态保持，负基线钳零。 }
procedure TestJobHeartbeat;
begin
  CheckFalse(JobStateIsTerminal(jsRunning), 'running not terminal');
  CheckTrue(JobStateIsTerminal(jsDone), 'done terminal');
  CheckTrue(JobStateIsTerminal(jsFailed), 'failed terminal');
  CheckTrue(JobStateIsTerminal(jsCancelled), 'cancelled terminal');
  CheckEqual(Int64(1), JobHeartbeatTick(jsRunning, 0), 'running 0->1');
  CheckEqual(Int64(6), JobHeartbeatTick(jsRunning, 5), 'running 5->6');
  CheckEqual(Int64(1), JobHeartbeatTick(jsRunning, -3), 'running neg clamps');
  CheckEqual(Int64(7), JobHeartbeatTick(jsDone, 7), 'done holds');
  CheckEqual(Int64(7), JobHeartbeatTick(jsFailed, 7), 'failed holds');
  CheckEqual(Int64(7), JobHeartbeatTick(jsCancelled, 7), 'cancelled holds');
  CheckEqual(Int64(0), JobHeartbeatTick(jsDone, -2), 'terminal neg clamps');
end;

{ P2-4 jobs Tick 收割：无前台 turn 时宿主节拍推进心跳 + 终态落轨一次
  （fmGated 门控：running 期 Tick 只推心跳不落轨；放行后 Tick 落轨恰一；
  二次 Tick/Drain 不双记；nil 会话只推心跳不落轨）。 }
procedure TestJobsTickHarvest;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  Msg: TMessage;
  St: TJobState;
  Beat: Int64;
  K: Integer;
begin
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-tick-harvest');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated"}', [], Sess, 't0', Id, Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    { running 期：Tick 推心跳，终态数为 0，不落轨 }
    CheckEqual(Int64(0), Int64(Reg.Tick(Sess, 't-beat1')), 'running tick reaps none');
    CheckEqual(Int64(0), Int64(Reg.Tick(Sess, 't-beat2')), 'running tick reaps none');
    CheckTrue(Reg.BeatById(Id, Beat) and (Beat = 2), 'beat advanced twice');
    CheckTrue(Reg.JobById(Id, St) and (St = jsRunning), 'still running');
    CheckFalse(HasEventKind(Sess, EK_JOB_FINISHED), 'no finish while running');
    { nil 会话：只推心跳不落轨不崩 }
    CheckEqual(Int64(0), Int64(Reg.Tick(nil, 't-beat3')), 'nil session reaps none');
    CheckTrue(Reg.BeatById(Id, Beat) and (Beat = 3), 'nil tick still beats');
    { 放行→终态：Tick/Wait 任一路落轨恰一（放行后 worker 仍需跑完
      尾轮才终态，Tick 先到即见 running 报 0，终态恰一次由两路共保） }
    H.ReleaseEv.SetEvent;
    K := Reg.Tick(Sess, 't2');
    CheckTrue((K = 0) or (K = 1), 'tick reaps at most one terminal');
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok),
      'wait terminal or already harvested');
    CheckTrue(HasEventKind(Sess, EK_JOB_FINISHED), 'finish recorded once');
    { 二次 Tick 与 Drain 皆不双记（R-G26 终态恰一次，Tick 路同判据） }
    CheckEqual(Int64(0), Int64(Reg.Tick(Sess, 't3')), 'second tick reaps none');
    CheckFalse(Reg.DrainFinished(Sess, 't4', Msg), 'drain after tick stays false');
    CheckFalse(Reg.BeatById('job-ghost', Beat), 'unknown beat false');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ P2-5 jobs 状态快照：单锁整表值拷贝（Id/State/Beat/Recorded），只读不收割
  （空表即空数组；running 行 Recorded=False；Tick 推心跳后 Beat 可见；
  放行终态后 Recorded=True；fmGated 安全模式：finally 前必放行）。 }
procedure TestJobsSnapshot;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  S: TJobSnapshotArray;
  St: TJobState;
begin
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-snapshot');
  try
    CheckEqual(Int64(0), Int64(Length(Reg.Snapshot)), 'empty table empty snap');
    CheckTrue(Reg.StartJob('{"prompt":"gated"}', [], Sess, 't0', Id, Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    S := Reg.Snapshot;
    CheckEqual(Int64(1), Int64(Length(S)), 'one row while running');
    CheckTrue(S[0].Id = Id, 'row carries id');
    CheckTrue(Reg.JobById(Id, St) and (S[0].State = St), 'row state matches query');
    CheckTrue(S[0].State = jsRunning, 'running while gated');
    CheckFalse(S[0].Recorded, 'not recorded while running');
    CheckEqual(Int64(0), S[0].Beat, 'beat zero before tick');
    CheckEqual(Int64(0), Int64(Reg.Tick(Sess, 't-beat1')), 'running tick reaps none');
    S := Reg.Snapshot;
    CheckEqual(Int64(1), S[0].Beat, 'beat advanced by tick');
    CheckFalse(S[0].Recorded, 'tick alone records nothing while running');
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait terminal');
    S := Reg.Snapshot;
    CheckEqual(Int64(1), Int64(Length(S)), 'row survives harvest');
    CheckTrue(S[0].State <> jsRunning, 'terminal after release');
    CheckTrue(S[0].Recorded, 'recorded after terminal');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ J-T1 三值取消（shipped CancelJobPrev 直驱：快照先于打断；运行中=killed，
  终态=already_exited 幂等，缺席=not_found）。 }
procedure TestJCancelPrevThreeValued;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err, OutTxt: string;
  Ok: Boolean;
  Prev: TJobState;
  Outcome: TJobKillOutcome;
begin
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-prev');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated"}', [], Sess, 't0', Id, Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckTrue(Reg.CancelJobPrev(Id, Prev, Outcome), 'prev ok');
    CheckTrue(Prev = jsRunning, 'prev running');
    CheckTrue(Outcome = koKilled, 'outcome killed');
    CheckEqual('killed', JobKillOutcomeToStr(koKilled), 'killed text');
    CheckEqual('already_exited', JobKillOutcomeToStr(koAlreadyExited), 'exited text');
    CheckEqual('not_found', JobKillOutcomeToStr(koNotFound), 'notfound text');
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    CheckTrue(Reg.CancelJobPrev(Id, Prev, Outcome), 'second prev ok');
    CheckTrue(Outcome = koAlreadyExited, 'terminal already exited');
    CheckTrue(Reg.CancelJobPrev('jobzzz', Prev, Outcome) = False, 'unknown prev false');
    CheckTrue(Outcome = koNotFound, 'unknown not found');
    CheckTrue(Length(Reg.KnownIds) >= 1, 'known ids non-empty');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ J-T1 首个终态等待（shipped WaitAny 直驱：空即-1；终态下标；只读不收割）。 }
procedure TestJWaitAnyFirstTerminal;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id1, Id2, Err, OutTxt: string;
  Ok: Boolean;
  Ids: array of string;
begin
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-waitany');
  try
    CheckEqual(Int64(-1), Int64(Reg.WaitAny([], 0)), 'empty array -1');
    CheckTrue(Reg.StartJob('{"prompt":"echo one"}', [], Sess, 't0', Id1, Err), 'start 1');
    CheckTrue(Reg.StartJob('{"prompt":"echo two"}', [], Sess, 't0', Id2, Err), 'start 2');
    CheckTrue(Reg.WaitJob(Id1, Sess, 't1', -1, OutTxt, Ok), 'wait 1');
    SetLength(Ids, 2);
    Ids[0] := Id1;
    Ids[1] := Id2;
    CheckEqual(Int64(0), Int64(Reg.WaitAny(Ids, 0)), 'first terminal index 0');
    CheckTrue(Reg.WaitJob(Id2, Sess, 't1', -1, OutTxt, Ok), 'wait 2');
    CheckEqual(Int64(0), Int64(Reg.WaitAny(Ids, 0)), 'still first wins');
    CheckEqual(Int64(-1), Int64(Reg.WaitAny(['jobzzz'], 0)), 'unknown -1');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ J-T1 追料 + 钳制纯面（shipped ExtendJob/JobWaitClamp 直驱）。 }
procedure TestJExtendAndClamp;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id, Err: string;
  Ok: Boolean;
  OutTxt: string;
begin
  CheckEqual(Int64(3600000), JobWaitClamp(99999999), 'large clamped');
  CheckEqual(Int64(-1), JobWaitClamp(-1), 'infinite kept');
  CheckEqual(Int64(0), JobWaitClamp(0), 'zero kept');
  CheckEqual(Int64(100), JobWaitClamp(100), 'small passthrough');
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-extend');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated job"}', [], Sess, 't0', Id, Err), 'start');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'member entered');
    CheckFalse(Reg.ExtendJob(Id, 'garbage', Err), 'illegal rejected');
    CheckTrue(Err <> '', 'reason named');
    CheckTrue(Reg.ExtendJob(Id, '{"prompt":"followup"}', Err), 'extend ok');
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id, Sess, 't1', -1, OutTxt, Ok), 'wait');
    CheckFalse(Reg.ExtendJob(Id, '{"prompt":"late"}', Err), 'terminal refused');
    CheckEqual(JobFinishedText(Id), Err, 'finished leg equals single-source');
    CheckFalse(Reg.ExtendJob('job-nope', '{"prompt":"x"}', Err), 'unknown refused');
    CheckEqual(JobUnknownText('job-nope'), Err, 'unknown leg equals single-source');
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ R717 追料三文案单源（三腿同词消费；改词即本腿红；纯面三全串钉住 + 未知/终态双真路等值；拒收腿需 SendMessage 假失败面只钉纯面）。 }
procedure TestJExtendTextsSingleSource;
begin
  CheckEqual('unknown job: j', JobUnknownText('j'), 'unknown pure pinned');
  CheckEqual('job already finished: j', JobFinishedText('j'), 'finished pure pinned');
  CheckEqual('job extend refused: j', JobExtendRefusedText('j'), 'refused pure pinned');
end;

{ J-T2 会话级联 + 静默 + 归因 + 提醒（shipped CancelSessionJobs/SetSilent/
  JobReasonForState/JobsResumeReminder 直驱）。 }
procedure TestJCancelSessionSilentReason;
var
  H: TFakeSubHost;
  HostRef: ISubagentHost;
  G: TTeamIdGen;
  R: TSubagentRegistry;
  Reg: TJobRegistry;
  Sess: TSession;
  Id1, Id2, Err, OutTxt: string;
  Ok: Boolean;
  Msg: TMessage;
  TRs: TToolResultArray;
  Snap: TJobSnapshotArray;
  Rem: string;
  Owners: array of string;
begin
  CheckEqual('completed', JobReasonForState(jsDone), 'done reason');
  CheckEqual('failed', JobReasonForState(jsFailed), 'failed reason');
  CheckEqual('interrupted', JobReasonForState(jsCancelled), 'cancel reason');
  MakeJobs(fmGated, H, HostRef, G, R, Reg, Sess, 'job-sess');
  try
    CheckTrue(Reg.StartJob('{"prompt":"gated one"}', [], Sess, 't0', Id1, Err), 'start 1');
    CheckTrue(H.Entered.WaitTimeout(5000000000), 'entered 1');
    SetLength(Owners, 1);
    Owners[0] := Sess.Id;
    CheckEqual(Int64(1), Int64(Reg.CancelSessionJobs(Owners)), 'cascade cancels one');
    CheckEqual(Int64(0), Int64(Reg.CancelSessionJobs(['no-such-session'])), 'no match zero');
    CheckTrue(Reg.StartJob('{"prompt":"gated two"}', [], Sess, 't1', Id2, Err), 'start 2');
    Snap := Reg.Snapshot;
    Rem := JobsResumeReminder(Snap);
    CheckTrue(Pos('background jobs still running', Rem) > 0, 'reminder names running');
    Reg.SetSilent(True);
    H.ReleaseEv.SetEvent;
    CheckTrue(Reg.WaitJob(Id1, Sess, 't2', -1, OutTxt, Ok), 'wait cancelled');
    CheckTrue(Reg.WaitJob(Id2, Sess, 't2', -1, OutTxt, Ok), 'wait second');
    CheckFalse(Reg.DrainFinished(Sess, 't3', Msg), 'silent done drains nothing new');
    Reg.SetSilent(False);
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
  MakeJobs(fmEcho, H, HostRef, G, R, Reg, Sess, 'job-silent-echo');
  try
    Reg.SetSilent(True);
    CheckTrue(Reg.StartJob('{"prompt":"echo one"}', [], Sess, 't0', Id1, Err), 'start echo');
    CheckTrue(Reg.WaitJob(Id1, Sess, 't1', -1, OutTxt, Ok), 'wait echo');
    CheckFalse(Reg.DrainFinished(Sess, 't2', Msg), 'silent done no message');
    Reg.SetSilent(False);
  finally
    FreeJobs(H, G, R, Reg, Sess);
    ClearTools;
  end;
end;

{ P3-bp 断点纯 registry：设/覆/清/列表/命中/计数（零 IO，键精确匹配）。 }
procedure TestBreakpointRegistry;
var
  R: TBreakpointRegistry;
  Hit: TBreakpoint;
  L: TBreakpointArray;
begin
  R := Default(TBreakpointRegistry);
  CheckFalse(BreakpointSet(R, '', 'k1', True), 'empty id refused');
  CheckFalse(BreakpointSet(R, 'b1', '', True), 'empty key refused');
  CheckTrue(BreakpointSet(R, 'b1', 'Exec:{"a":1}', True), 'set b1');
  CheckTrue(BreakpointSet(R, 'b2', 'ReadFile:{"p":"x"}', False), 'set b2 off');
  CheckEqual(Int64(2), Int64(Length(BreakpointList(R))), 'two entries');
  CheckEqual(Int64(1), Int64(BreakpointEnabledCount(R)), 'one enabled');
  CheckTrue(BreakpointHitCheck(R, 'Exec:{"a":1}', Hit), 'exact key hits');
  CheckEqual('b1', Hit.Id, 'hit carries id');
  CheckFalse(BreakpointHitCheck(R, 'ReadFile:{"p":"x"}', Hit), 'disabled misses');
  CheckFalse(BreakpointHitCheck(R, 'Exec:{"a":2}', Hit), 'near key misses');
  CheckFalse(BreakpointHitCheck(R, '', Hit), 'empty key misses');
  CheckTrue(BreakpointSet(R, 'b1', 'Exec:{"a":9}', False), 'same id overwrites');
  CheckEqual(Int64(2), Int64(Length(BreakpointList(R))), 'no dup rows');
  CheckFalse(BreakpointHitCheck(R, 'Exec:{"a":1}', Hit), 'old key gone');
  CheckTrue(BreakpointClear(R, 'b2'), 'clear b2');
  CheckFalse(BreakpointClear(R, 'b2'), 'double clear false');
  CheckFalse(BreakpointClear(R, ''), 'empty clear false');
  L := BreakpointList(R);
  CheckEqual(Int64(1), Int64(Length(L)), 'one left');
  CheckEqual('b1', L[0].Id, 'b1 remains');
  CheckEqual(Int64(0), Int64(BreakpointEnabledCount(R)), 'none enabled');
end;

{ P2-17 tool-name-only 宽匹配（exact 优先，宽匹配兜底；裸 tool 名条目
  命中该 tool 全调用；禁 tool 名关闭宽匹配；子串/通配不做；名键单源）。 }
procedure TestBreakpointNameOnly;
var
  R: TBreakpointRegistry;
  Hit: TBreakpoint;
begin
  R := Default(TBreakpointRegistry);
  CheckTrue(BreakpointSet(R, 'w1', BreakpointNameKeyOf('Exec'), True),
    'name-only entry set');
  CheckTrue(BreakpointHitCheck(R, 'Exec:{"a":1}', Hit), 'name hits any input');
  CheckEqual('w1', Hit.Id, 'wide hit carries id');
  CheckTrue(BreakpointHitCheck(R, 'Exec:{"b":[1,2]}', Hit),
    'name hits other input');
  CheckFalse(BreakpointHitCheck(R, 'Read:{"a":1}', Hit),
    'other tool misses');
  CheckFalse(BreakpointHitCheck(R, '', Hit), 'empty misses');
  CheckEqual('', BreakpointNameKeyOf(''), 'empty name empty key');
  CheckTrue(BreakpointSet(R, 'e1', 'Exec:{"a":1}', True), 'exact entry set');
  CheckTrue(BreakpointHitCheck(R, 'Exec:{"a":1}', Hit), 'exact still hits');
  CheckEqual('e1', Hit.Id, 'exact wins over wide');
  CheckTrue(BreakpointSet(R, 'w1', BreakpointNameKeyOf('Exec'), False),
    'wide disabled');
  CheckFalse(BreakpointHitCheck(R, 'Exec:{"z":0}', Hit),
    'disabled wide misses');
end;

{ P3-bptui 命中名形纯面：起始保留前缀判定 + Id 提取（TUI 确认框双选项/
  键路吞 a/桥拒 Always 三方同判据；中缀/空串/大小写变形一律 False）。 }
procedure TestBreakpointHitPolicy;
begin
  CheckTrue(IsBreakpointHitTool(kBreakpointHitPrefix + 'bp1'), 'hit prefix true single-source');
  CheckFalse(IsBreakpointHitTool('__doom_loop__'), 'doom loop false');
  CheckFalse(IsBreakpointHitTool('Read'), 'plain tool false');
  CheckFalse(IsBreakpointHitTool(''), 'empty false');
  CheckFalse(IsBreakpointHitTool('x' + kBreakpointHitPrefix + 'bp1'), 'infix false single-source');
  CheckFalse(IsBreakpointHitTool('__BREAKPOINT__:bp1'), 'case differs false');
  CheckEqual('bp1', BreakpointHitIdOf(kBreakpointHitPrefix + 'bp1'), 'id extracted single-source');
  CheckEqual('', BreakpointHitIdOf('Read'), 'non-hit no id');
  CheckEqual('', BreakpointHitIdOf(''), 'empty no id');
end;

{ P3-bptui 列表行文 + 快照纯面：空表 'no breakpoints'；'id on|off' 逗点
  拼接；快照断引用共享（桥侧后继变更不撕裂已推送 turn 视图）。 }
procedure TestBreakpointListNoteSnapshot;
var
  R, S: TBreakpointRegistry;
begin
  R := Default(TBreakpointRegistry);
  CheckEqual('no breakpoints', BreakpointListNote(R), 'empty note');
  CheckTrue(BreakpointSet(R, 'b1', 'Exec:{"a":1}', True), 'set b1');
  CheckTrue(BreakpointSet(R, 'b2', 'Read:{"p":"x"}', False), 'set b2');
  CheckEqual('b1 on, b2 off', BreakpointListNote(R), 'rows joined');
  S := BreakpointSnapshot(R);
  CheckEqual(Int64(2), Int64(Length(S.Entries)), 'snapshot same content');
  CheckTrue(BreakpointSet(R, 'b3', 'Bash:{"c":"y"}', True), 'grow management');
  CheckEqual(Int64(2), Int64(Length(S.Entries)), 'snapshot insulated');
  CheckTrue(BreakpointSet(R, 'b1', 'Exec:{"a":2}', False), 'overwrite mgmt');
  CheckEqual('Exec:{"a":1}', S.Entries[0].ApprovalKey, 'snapshot key frozen');
end;

{ P2-57 启停显示词单源纯面（True 即 'on'，False 即 'off'；
  ListNote 与面板行同词消费，见 runtime CONTRACT §3.3）。
  P2-65 空表词单源纯面（BreakpointEmptyNoteText 即 ListNote 空表词；
  跟随行文/桩空表/泵缺席/解析空判五处同词消费）。 }
procedure TestBreakpointEnabledStateText;
begin
  CheckEqual('on', BreakpointEnabledStateText(True), 'enabled word on');
  CheckEqual(BreakpointEmptyNoteText, 'no breakpoints', 'empty word literal');
  CheckEqual('off', BreakpointEnabledStateText(False), 'disabled word off');
  CheckEqual(BreakpointEmptyNoteText, BreakpointListNote(Default(TBreakpointRegistry)), 'empty note single-source');
end;

{ P3-bp-wire 接线门测：命中→人工门（具名 __breakpoint__:）；拒即暂停
  （'breakpoint paused'，与 'user denied' 区分）；批即本次放行且不写
  ApprovalStore（下次同 key 仍命中）；无确认通道即暂停 fail-closed。 }
procedure TestBreakpointTurnWiring;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TJobsTurnProvider;
  R: TBreakpointRegistry;
  Key: string;
  S: string;
  Store: TApprovalStore;
  Ok: Boolean;
begin
  Key := MakeApprovalKey(TOOL_RUN_AGENT, '{"prompt":"bg-task"}');
  { 拒即暂停 }
  Sess := TSession.Create('bp-deny');
  Rt := TRuntime.Create;
  try
    Prov := TJobsTurnProvider.Create;
    Prov.FgFirst := True;
    SetupJobsTurn(Rt, Prov);
    R := Default(TBreakpointRegistry);
    CheckTrue(BreakpointSet(R, 'bp1', Key, True), 'set bp1');
    Rt.SetBreakpoints(R);
    BpConfirmCalls := 0;
    BpConfirmName := '';
    BpConfirmReason := '';
    BpApproveValue := False;
    Rt.Assembly.SetConfirmCallback(@BpConfirmHandler);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('go fg');
    CheckEqual(Int64(1), Int64(BpConfirmCalls), 'deny asks once');
    CheckTrue(Pos(kBreakpointHitPrefix + 'bp1', BpConfirmName) = 1, 'deny names bp single-source');
    CheckEqual(code888.runtime.turn.TurnBreakpointHitReasonText('run_agent'), BpConfirmReason, 'deny reason single-source');
    S := SessionToolText(Sess);
    CheckTrue(Pos(code888.runtime.turn.kTurnBreakpointPausedPrefix + ': run_agent', S) > 0, 'deny pauses named single-source');
    CheckTrue(Pos('user denied', S) = 0, 'deny not misworded');
    CheckFalse(Pos('bg-out', S) > 0, 'deny blocks exec');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
  { 批即本次放行 + 不写 store }
  Sess := TSession.Create('bp-allow');
  Rt := TRuntime.Create;
  try
    Prov := TJobsTurnProvider.Create;
    Prov.FgFirst := True;
    SetupJobsTurn(Rt, Prov);
    R := Default(TBreakpointRegistry);
    CheckTrue(BreakpointSet(R, 'bp1', Key, True), 'set bp1');
    Rt.SetBreakpoints(R);
    BpConfirmCalls := 0;
    BpConfirmName := '';
    BpApproveValue := True;
    Rt.Assembly.SetConfirmCallback(@BpConfirmHandler);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('go fg');
    CheckEqual(Int64(1), Int64(BpConfirmCalls), 'allow asks once');
    CheckTrue(Pos(kBreakpointHitPrefix + 'bp1', BpConfirmName) = 1, 'allow names bp single-source');
    S := SessionToolText(Sess);
    CheckTrue(Pos('bg-out', S) > 0, 'allow executes');
    CheckTrue(Pos(code888.runtime.turn.kTurnBreakpointPausedPrefix, S) = 0, 'allow not paused single-source');
    Store := Rt.Assembly.GetApprovalStore;
    CheckFalse(ApprovalStoreHas(Store, Key, Ok), 'allow writes no store');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
  { 无确认通道即暂停 fail-closed }
  Sess := TSession.Create('bp-noconfirm');
  Rt := TRuntime.Create;
  try
    Prov := TJobsTurnProvider.Create;
    Prov.FgFirst := True;
    SetupJobsTurn(Rt, Prov);
    R := Default(TBreakpointRegistry);
    CheckTrue(BreakpointSet(R, 'bp1', Key, True), 'set bp1');
    Rt.SetBreakpoints(R);
    Rt.Assembly.SetConfirmCallback(nil);
    Rt.BindSession(Sess, False);
    Rt.RunTurnText('go fg');
    S := SessionToolText(Sess);
    CheckTrue(Pos(code888.runtime.turn.kTurnBreakpointPausedPrefix + ': run_agent', S) > 0, 'no channel pauses single-source');
    CheckTrue(Pos(code888.runtime.turn.kTurnNoConfirmChannelSuffix, S) > 0, 'no channel named single-source');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

begin
  ProbeMu := Mutex;
  T := TTestSuite.Create('jobs');
  T.Test('background key strict', @TestInputWantsBackground);
  T.Test('job start', @TestJobStart);
  T.Test('job wait', @TestJobWait);
  T.Test('job wait timeout', @TestJobWaitTimeout);
  T.Test('job cancel', @TestJobCancel);
  T.Test('job promote', @TestJobPromote);
  T.Test('job drain once', @TestJobDrain);
  T.Test('job table full', @TestJobTableFull);
  T.Test('job unknown', @TestJobUnknown);
  T.Test('E2 job gate slot', @TestJobGateSlotPerStart);
  T.Test('E2 job gate full rejects', @TestJobGateFullRejectsNamed);
  T.Test('E2 table and gate distinct', @TestJobTableAndGateDistinct);
  T.Test('E2 shared gate registries', @TestJobSharedGateAcrossRegistries);
  T.Test('E3 turn file lane read', @TestTurnFileLaneRead);
  T.Test('job output trunc', @TestJobOutputTrunc);
  T.Test('turn background roundtrip', @TestTurnBackground);
  T.Test('turn non-bool foreground', @TestTurnBackgroundSerial);
  T.Test('turn cancel job api', @TestTurnCancelJob);
  T.Test('K6.4 job validate rejects illegal', @TestK64ValidateRejects);
  T.Test('P2-125 job input-check single-source', @TestJobInputCheckSingleSource);
  T.Test('K6.4 job journal replays', @TestK64JournalReplay);
  T.Test('D-T4 job gate shed audited', @TestJobGateShedAudited);
  T.Test('Jobs drain terminal once (R-G26)', @TestJobsDrainTerminalOnce);
  T.Test('M-P2L1 job heartbeat tick', @TestJobHeartbeat);
  T.Test('P2-4 jobs tick harvest', @TestJobsTickHarvest);
  T.Test('P2-5 jobs snapshot', @TestJobsSnapshot);
  T.Test('J-T1 cancel prev three-valued', @TestJCancelPrevThreeValued);
  T.Test('J-T1 wait-any first terminal', @TestJWaitAnyFirstTerminal);
  T.Test('J-T1 extend and clamp', @TestJExtendAndClamp);
  T.Test('R717 extend texts single-source', @TestJExtendTextsSingleSource);
  T.Test('J-T2 cancel session silent reason', @TestJCancelSessionSilentReason);
  T.Test('P2-17 breakpoint tool-name-only', @TestBreakpointNameOnly);
  T.Test('P2-57 breakpoint enabled state text', @TestBreakpointEnabledStateText);
  T.Test('P3-bp breakpoint registry', @TestBreakpointRegistry);
  T.Test('P3-bptui breakpoint hit policy', @TestBreakpointHitPolicy);
  T.Test('P3-bptui breakpoint list note+snapshot', @TestBreakpointListNoteSnapshot);
  T.Test('P3-bp-wire breakpoint turn wiring', @TestBreakpointTurnWiring);
  if not T.Run then
  begin
    CleanupTempPaths;
    Halt(1);
  end;
  CleanupTempPaths;
end.
