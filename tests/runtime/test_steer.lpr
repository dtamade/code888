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
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.test,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.cluster,
  code888.runtime.steer,
  code888.tools;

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
    { turn 进行中提交 steer（与 turn 同线程：盒锁守卫保证并发安全） }
    Rt.SteerTurnText('redirect now', stCurrent);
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
      Rt.SteerTurnText('   ', stCurrent);
    except
      on E: EClusterRuntimeError do
        Raised := True;
    end;
    CheckTrue(Raised, 'blank steer rejected');
    CheckEqual(Int64(0), Int64(Rt.SteerBox.PendingCount), 'box untouched');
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
    QId := Rt.SteerTurnText('later please', stNext);
    CheckTrue(QId <> '', 'queue id returned');
    CheckEqual(Int64(1), Int64(Rt.PendingQueueCount), 'queued');
    CheckEqual(Int64(0), Int64(Rt.SteerBox.PendingCount), 'box empty');
    CheckTrue(Rt.RunNextQueued, 'run queued steer');
    CheckEqual(Int64(0), Int64(Rt.PendingQueueCount), 'drained');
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
    CheckEqual(Int64(0), Int64(Rt.SteerBox.PendingCount), 'box empty');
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
    Rt.SteerTurnText('keep me', stCurrent);
    Rt.Cancel;
    CheckEqual(Int64(1), Int64(Rt.SteerBox.PendingCount),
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

begin
  T := TTestSuite.Create('steer');
  T.Test('box fifo order', @TestBoxOrder);
  T.Test('box cap drops oldest', @TestBoxCapDrop);
  T.Test('target strings', @TestTargetStr);
  T.Test('drain records message', @TestDrainToSession);
  T.Test('blank steer rejected', @TestBlankRejected);
  T.Test('stNext queues', @TestNextQueues);
  T.Test('mid-turn redirect re-infers', @TestMidTurnRedirect);
  T.Test('cancel preserves steer', @TestCancelPreserves);
  if not T.Run then
    Halt(1);
end.
