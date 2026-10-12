program test_interject;

{**
 * Wave 2 刀 8 插话与取消三态门测（runtime 模块）。
 * 插话抢占（批首/批间中断剩余调用 + 审计事件 + 重推理可见）与
 * 取消三态（always_stop / always_continue / ask 经确认通道）。
 * 对照 grok turn.rs（借三态语义）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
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
  code888.runtime.cluster,
  code888.runtime.steer,
  code888.tools,
  code888.workspace.permission;

var
  T: TTestSuite;

{ ── 探针（A 在执行中注入插话；B 观测是否被中断） ─────────────────────────── }

var
  GInterjectRt: TRuntime;
  GInterjectText: string;
  ExecA: Integer;
  ExecB: Integer;
  ProbeMu: INativeMutex;

function ToolIjProbeA(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  ProbeMu.Acquire;
  try
    Inc(ExecA);
  finally
    ProbeMu.Release;
  end;
  if GInterjectRt <> nil then
  begin
    GInterjectRt.Steer.Interject(GInterjectText);
    GInterjectRt := nil;
  end;
  AResult := MakeToolResultOkText('', 'a-hit');
  Result := True;
end;

function ToolIjProbeB(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  ProbeMu.Acquire;
  try
    Inc(ExecB);
  finally
    ProbeMu.Release;
  end;
  AResult := MakeToolResultOkText('', 'b-hit');
  Result := True;
end;

procedure RegisterIjProbes;
var
  B: IJsonBuilder;
begin
  ClearTools;
  ProbeMu.Acquire;
  try
    ExecA := 0;
    ExecB := 0;
  finally
    ProbeMu.Release;
  end;
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  CheckTrue(RegisterTool('IjProbeA', 'ij a', TOwnedJson(B.ToString),
    pcRead, seNone, @ToolIjProbeA), 'register a');
  B := JsonBuilder(32);
  B.BeginObject;
  B.EndObject;
  CheckTrue(RegisterTool('IjProbeB', 'ij b', TOwnedJson(B.ToString),
    pcRead, seNone, @ToolIjProbeB), 'register b');
end;

{ ── provider（批/单/门控三式） ───────────────────────────────────────────── }

type
  TIjMode = (imBatch, imSingle, imGated);

  TIjProvider = class(TInterfacedObject, TLLMProvider)
  private
    FMu: INativeMutex;
  public
    Mode: TIjMode;
    InjectOnFirst: Boolean;
    CallCount: Integer;
    SawIj: Boolean;
    Entered: IEvent;
    ReleaseEv: IEvent;
    constructor Create(AMode: TIjMode);
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

function IjToolUse(const AToolId, AToolName: string): TStreamDeltaArray;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0] := EmptyStreamDelta;
  Result[0].Kind := sdkToolUseStart;
  Result[0].ToolId := AToolId;
  Result[0].ToolName := AToolName;
  Result[0].ToolIndex := 0;
  Result[1] := EmptyStreamDelta;
  Result[1].Kind := sdkToolUseEnd;
  Result[1].ToolId := AToolId;
  Result[1].ToolInput := TOwnedJson('{"path":"/tmp/ij.txt"}');
  Result[2] := EmptyStreamDelta;
  Result[2].Kind := sdkMessageEnd;
  Result[2].FinishReason := frToolCalls;
  Result[2].Done := True;
end;

function IjText(const AText: string): TStreamDeltaArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := EmptyStreamDelta;
  Result[0].Kind := sdkTextDelta;
  Result[0].Text := AText;
  Result[1] := EmptyStreamDelta;
  Result[1].Kind := sdkMessageEnd;
  Result[1].FinishReason := frStop;
  Result[1].Done := True;
end;

function IjBatch: TStreamDeltaArray;
begin
  Result := nil;
  SetLength(Result, 5);
  Result[0] := EmptyStreamDelta;
  Result[0].Kind := sdkToolUseStart;
  Result[0].ToolId := 'ca';
  Result[0].ToolName := 'IjProbeA';
  Result[0].ToolIndex := 0;
  Result[1] := EmptyStreamDelta;
  Result[1].Kind := sdkToolUseEnd;
  Result[1].ToolId := 'ca';
  Result[1].ToolInput := TOwnedJson('{"path":"/tmp/ij.txt"}');
  Result[2] := EmptyStreamDelta;
  Result[2].Kind := sdkToolUseStart;
  Result[2].ToolId := 'cb';
  Result[2].ToolName := 'IjProbeB';
  Result[2].ToolIndex := 1;
  Result[3] := EmptyStreamDelta;
  Result[3].Kind := sdkToolUseEnd;
  Result[3].ToolId := 'cb';
  Result[3].ToolInput := TOwnedJson('{"path":"/tmp/ij.txt"}');
  Result[4] := EmptyStreamDelta;
  Result[4].Kind := sdkMessageEnd;
  Result[4].FinishReason := frToolCalls;
  Result[4].Done := True;
end;

constructor TIjProvider.Create(AMode: TIjMode);
begin
  inherited Create;
  FMu := Mutex;
  Mode := AMode;
  Entered := Event(True);
  ReleaseEv := Event(True);
end;

procedure TIjProvider.SetAPIKey(const Key: string);
begin
end;

function TIjProvider.APIKey: string;
begin
  Result := '';
end;

procedure TIjProvider.SetKeyEnvName(const AName: string);
begin
end;

function TIjProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TIjProvider.SetBaseURL(const URL: string);
begin
end;

function TIjProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDeltaArray;
  N: Integer;
  I, J: Integer;
begin
  FMu.Acquire;
  try
    Inc(CallCount);
    N := CallCount;
  finally
    FMu.Release;
  end;
  if InjectOnFirst and (N = 1) and (GInterjectRt <> nil) then
  begin
    GInterjectRt.Steer.Interject(GInterjectText);
    GInterjectRt := nil;
  end;
  if N >= 2 then
    for I := 0 to High(Messages) do
      for J := 0 to High(Messages[I].Parts) do
        if (Messages[I].Parts[J].Kind = pkText) and
          (Pos(GInterjectText, Messages[I].Parts[J].Text) > 0) then
          SawIj := True;
  case Mode of
    imBatch:
      if N = 1 then
        D := IjBatch
      else
        D := IjText('batch-final');
    imSingle:
      if N = 1 then
        D := IjToolUse('cs', 'IjProbeA')
      else
        D := IjText('single-final');
    imGated:
      if N = 1 then
      begin
        Entered.SetEvent;
        ReleaseEv.Wait;
        D := IjToolUse('cg', 'IjProbeA');
      end
      else
        D := IjText('gated-final');
  end;
  Result := TBufferedCompletion.Create(D);
end;

function TIjProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ ── 确认通道 ────────────────────────────────────────────────────────────── }

var
  IjConfirmResult: Boolean;
  IjConfirmCount: Integer;

function IjConfirmHandler(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  Inc(IjConfirmCount);
  AApproved := IjConfirmResult;
  AFeedback := '';
  AAlways := False;
  Result := True;
end;

{ ── 取消线程 ────────────────────────────────────────────────────────────── }

type
  PCancelTask = ^TCancelTask;
  TCancelTask = record
    Rt: TRuntime;
    DelayMs: Integer;
    ReleaseEv: IEvent;
  end;

procedure CancelTaskProc(AData: Pointer);
begin
  SleepMs(PCancelTask(AData)^.DelayMs);
  PCancelTask(AData)^.Rt.Cancel;
  if PCancelTask(AData)^.ReleaseEv <> nil then
    PCancelTask(AData)^.ReleaseEv.SetEvent;
end;

{ ── 装配 ────────────────────────────────────────────────────────────────── }

procedure SetupIjTurn(Rt: TRuntime; Prov: TIjProvider);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  RegisterIjProbes;
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.Assembly.SetToolContext(ToolCtx);
  Rt.SetProvider(Prov);
  IjConfirmCount := 0;
  Rt.Assembly.SetConfirmCallback(@IjConfirmHandler);
end;

function CountKind(ASess: TSession; const AKind: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to ASess.EventCount - 1 do
    if ASess.GetEvent(I).Kind = AKind then
      Inc(Result);
end;

function UserTextHas(ASess: TSession; const ANeedle: string): Boolean;
var
  I, J: Integer;
  M: TMessage;
begin
  Result := False;
  for I := 0 to ASess.MessageCount - 1 do
  begin
    M := ASess.GetMessage(I);
    if M.Role <> mrUser then
      Continue;
    for J := 0 to High(M.Parts) do
      if (M.Parts[J].Kind = pkText) and
        (Pos(ANeedle, M.Parts[J].Text) > 0) then
        Exit(True);
  end;
end;

function FinalText(ASess: TSession): string;
var
  M: TMessage;
begin
  Result := '';
  if ASess.MessageCount = 0 then
    Exit;
  M := ASess.GetMessage(ASess.MessageCount - 1);
  if Length(M.Parts) > 0 then
    Result := M.Parts[0].Text;
end;

{ P2-89：会话 tool 错误文串（批首/批间抢占腿同词钉住用；经 protocol 既有边
  CollectToolResults 取 Text+Error 全串，零新依赖边）。 }
function InterjectToolErrors(ASess: TSession): string;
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

{ ── 插话 ────────────────────────────────────────────────────────────────── }

procedure TestInterjectMidBatch;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TIjProvider;
begin
  Sess := TSession.Create('ij-mid');
  Rt := TRuntime.Create;
  try
    Prov := TIjProvider.Create(imBatch);
    SetupIjTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    GInterjectRt := Rt;
    GInterjectText := 'stop now';
    Rt.RunTurnText('go');
    GInterjectRt := nil;
    CheckEqual(Int64(1), Int64(ExecA), 'a ran');
    CheckEqual(Int64(0), Int64(ExecB), 'b interrupted');
    CheckTrue(Pos(kSteerInterjectInterrupted, InterjectToolErrors(Sess)) > 0, 'b error text single-source');
    CheckTrue(UserTextHas(Sess, 'stop now'), 'interject recorded');    CheckEqual(Int64(1), Int64(CountKind(Sess, EK_USER_MESSAGE_INTERJECTED)),
      'audit event');
    CheckTrue(Prov.SawIj, 're-infer saw it');
    CheckTrue(Pos('batch-final', FinalText(Sess)) > 0, 'final');
    CheckEqual(Int64(2), Int64(Prov.CallCount), '2 infers');
  finally
    GInterjectRt := nil;
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestInterjectPreBatch;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TIjProvider;
begin
  Sess := TSession.Create('ij-pre');
  Rt := TRuntime.Create;
  try
    Prov := TIjProvider.Create(imSingle);
    Prov.InjectOnFirst := True;
    SetupIjTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    GInterjectRt := Rt;
    GInterjectText := 'early stop';
    Rt.RunTurnText('go');
    GInterjectRt := nil;
    CheckEqual(Int64(0), Int64(ExecA), 'none ran');
    CheckTrue(UserTextHas(Sess, 'early stop'), 'interject recorded');
    CheckTrue(Prov.SawIj, 're-infer saw it');
    CheckTrue(Pos('single-final', FinalText(Sess)) > 0, 'final');
  finally
    GInterjectRt := nil;
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestInterjectBlank;
var
  Sess: TSession;
  Rt: TRuntime;
  Raised: Boolean;
begin
  Sess := TSession.Create('ij-blank');
  Rt := TRuntime.Create;
  try
    Rt.SetProvider(TFakeProvider.Create('reply'));
    Rt.BindSession(Sess, False);
    Raised := False;
    try
      Rt.Steer.Interject('   ');
    except
      on E: EClusterRuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'blank rejected');
    CheckEqual(Int64(0),
      Int64(CountKind(Sess, EK_USER_MESSAGE_INTERJECTED)), 'no event');
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

{ ── 三态 ────────────────────────────────────────────────────────────────── }

procedure RunGatedTurn(Rt: TRuntime; Prov: TIjProvider);
var
  Pool: IThreadPool;
  Task: TCancelTask;
begin
  Task.Rt := Rt;
  Task.DelayMs := 100;
  Task.ReleaseEv := Prov.ReleaseEv;
  Pool := ThreadPool(1);
  Pool.SubmitDirect(@Task, @CancelTaskProc);
  try
    Rt.RunTurnText('go gated');
  finally
    Pool.Shutdown;
  end;
end;

procedure TestPrefAskDeny;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TIjProvider;
begin
  Sess := TSession.Create('ij-askdeny');
  Rt := TRuntime.Create;
  try
    Prov := TIjProvider.Create(imGated);
    SetupIjTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.Steer.SetCancelPreference(cpAsk);
    CheckEqual(Ord(cpAsk), Ord(Rt.Steer.CancelPreference), 'getter');
    IjConfirmResult := False;
    RunGatedTurn(Rt, Prov);
    CheckTrue(Pos('gated-final', FinalText(Sess)) > 0, 'completed');
    CheckEqual(Int64(2), Int64(Prov.CallCount), '2 infers');
    CheckTrue(IjConfirmCount >= 1, 'asked');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestPrefAskAllow;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TIjProvider;
begin
  Sess := TSession.Create('ij-askallow');
  Rt := TRuntime.Create;
  try
    Prov := TIjProvider.Create(imGated);
    SetupIjTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.Steer.SetCancelPreference(cpAsk);
    IjConfirmResult := True;
    RunGatedTurn(Rt, Prov);
    CheckEqual(Int64(1), Int64(Prov.CallCount), 'stopped in gate');
    { 首次推理排空即打断：半截不落盘，仅 user 消息 }
    CheckEqual(Int64(1), Int64(Sess.MessageCount), 'user only');
    CheckEqual(Int64(0), Int64(ExecA), 'probe never ran');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestPrefContinue;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TIjProvider;
begin
  Sess := TSession.Create('ij-cont');
  Rt := TRuntime.Create;
  try
    Prov := TIjProvider.Create(imGated);
    SetupIjTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.Steer.SetCancelPreference(cpAlwaysContinue);
    IjConfirmResult := True;
    RunGatedTurn(Rt, Prov);
    CheckTrue(Pos('gated-final', FinalText(Sess)) > 0, 'completed');
    CheckEqual(Int64(0), Int64(IjConfirmCount), 'never asked');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

procedure TestPrefStop;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TIjProvider;
begin
  Sess := TSession.Create('ij-stop');
  Rt := TRuntime.Create;
  try
    Prov := TIjProvider.Create(imGated);
    SetupIjTurn(Rt, Prov);
    Rt.BindSession(Sess, False);
    Rt.Steer.SetCancelPreference(cpAlwaysStop);
    CheckEqual(Ord(cpAlwaysStop), Ord(Rt.Steer.CancelPreference), 'getter');
    Rt.Steer.SetCancelPreference(cpAlwaysContinue);
    CheckEqual(Ord(cpAlwaysContinue), Ord(Rt.Steer.CancelPreference),
      'getter 2');
    Rt.Steer.SetCancelPreference(cpAlwaysStop);
    RunGatedTurn(Rt, Prov);
    CheckEqual(Int64(1), Int64(Prov.CallCount), 'stopped in gate');
    CheckEqual(Int64(1), Int64(Sess.MessageCount), 'user only');
  finally
    Rt.Free;
    Sess.Free;
    ClearTools;
  end;
end;

begin
  ProbeMu := Mutex;
  T := TTestSuite.Create('interject');
  T.Test('interject mid-batch', @TestInterjectMidBatch);
  T.Test('interject pre-batch', @TestInterjectPreBatch);
  T.Test('interject blank', @TestInterjectBlank);
  T.Test('pref ask deny continues', @TestPrefAskDeny);
  T.Test('pref ask allow stops', @TestPrefAskAllow);
  T.Test('pref continue ignores', @TestPrefContinue);
  T.Test('pref stop explicit', @TestPrefStop);
  if not T.Run then
    Halt(1);
end.
