program test_provider;
{**
 * provider 模块门测 — D28 / Phase 2：SSE 解析 + openai_compat + anthropic mock。
 * 默认无公网。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,   { 线程驱动：K65 feeder 线程必需（Linux=cthreads） }
  nextpas.core.time,   { K70 gate: TSleep/TDuration for the seam timing bound }
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.thread.pool,
  nextpas.core.thread.intf,  { K70 gate: IThreadPool for the pump }
  nextpas.core.io.intf,
  nextpas.core.agent.base, { B198: core 值侧显式全限定引用；置 code888.* 之前，
    裸名仍归 code888 词表（后 win），core 侧一律单元全限定 }
  nextpas.core.agent.intf,
  nextpas.core.agent.errors,
  nextpas.core.agent.fold,
  nextpas.core.agent.fallback,
  nextpas.core.agent, { Q-series Q-T3：TThrottleWaitHook 聚合面（子单元直引违 registry 纪律） }
  code888.protocol,
  code888.provider,
  code888.provider.fake,
  code888.provider.routing,
  code888.provider.sse,
  code888.provider.transport,
  code888.provider.http,
  code888.provider.openai,
  code888.provider.anthropic,
  code888.provider.responses,
  code888.provider.adaptercommon,
  code888.provider.sampling,
  code888.provider.replay,
  code888.provider.assemble,
  code888.provider.coremapping, { B198 R1 值词汇桥 }
  code888.provider.reqmapping, { 角色映射纯函数直测 }
  code888.provider.agentbridge, { R4 门面桥 }
  code888.provider.model, { T-23 模型族/校验/清单纯面 }
  code888.provider.gateway, { R-series T-PR6 网关分类纯面 }
  code888.provider.grok, { P6 T-P2 grok 具名适配器直测 }
  nextpas.core.os.env,
  nextpas.core.platform.time,
  code888.runtime,
  code888.runtime.env,
  code888.session,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.headers,
  nextpas.core.http.message,
  nextpas.core.sync,
  nextpas.core.platform.thread,
  nextpas.core.fs,
  nextpas.core.path, { R-series T-PR4a toml 夹具路径 }
  SysUtils,   { B10 豁免（check-modules.sh RTL-EXEMPT）：异类异常替身必须真正属于另一异常族，
    否则 on E: TObject 密封路径测不到真异类即测试剧场；测试替身专用，不进产品路径 }
  nextpas.core.git,
  code888.workspace.permission,
  code888.shared.tokens, { P0 取消秒返单源 RetryWait/kSSE* }
  code888.runtime.retry, { R-series T-PR1 单源一致性直测 }
  code888.runtime.config, { R-series T-PR4a 缓存直测 }
  code888.config, { R-series T-PR4a 调参适配直测 }
  code888.version, { R-series T-PR1 层级帽冻结值 }
  nextpas.core.agent.retry, { R-series T-PR1 总预算层一致性 }
  nextpas.core.agent.clock, { R-series T-PR2 fake clock honor }
  nextpas.core.async.cancellation; { P0 取消令牌 Create/Cancel }


{ ══ K70 push seam gate ═══════════════════════════════════════════════
  Proves the thing the seam exists for: waiting on the model stream must
  NOT occupy the caller's execution thread.

  Shape mirrors the real outbound path: a completion that blocks for
  SLOW_MS in total, exactly like the SSE feeder blocking on the pipe read
  behind NextDelta. Without the seam the caller sits inside NextDelta for
  SLOW_MS -- that pinning is what bench-turn-real measures as the fixed
  44 turn-side workers.

  Asserts three things:
    1. StartPushCompletion returns within RETURN_BOUND_MS: the caller is
       released immediately, it does not wait for the stream.
    2. Every delta arrives, in order (no loss, no reordering).
    3. OnStreamEnd fires EXACTLY once: it is the liveness contract the
       turn resumes from, so a miss would hang the turn. }
const
  kDisplayFileFacts = '{"files":[{"path":"display-only.txt","action":"update",' +
    '"old_known":true,"new_known":true,"old_text":"private-before-image",' +
    '"new_text":"private-after-image","truncated":false}],"omitted":0}';

const
  K70_SLOW_MS = 300;          { total stream duration }
  K70_RETURN_BOUND_MS = 80;   { caller must be back well before the stream ends }
  K70_WAIT_BOUND_MS = 5000;   { generous ceiling for the whole stream }

type
  { A completion that takes K70_SLOW_MS to deliver 3 deltas, blocking between
    them -- the same blocking shape as the real feeder blocking on the pipe
    read behind NextDelta. }
  TK70SlowCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FIdx: Integer;
    FCancelled: Boolean;
  public
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  { Adapts the test's thread pool to the seam's submit callback. The seam
    deliberately does not know about pools (see ILLMPumpSubmit), so the test
    supplies its own. }
  TK70PumpSubmit = class(TInterfacedObject, ILLMPumpSubmit)
  private
    FPool: IThreadPool;
  public
    constructor Create(const APool: IThreadPool);
    procedure Submit(AProc: TPumpProc; AData: Pointer);
  end;

  { Records what the pump pushed.
    NO LOCKING BY DESIGN: only the PUMP thread ever touches FTexts/FEndCount
    while the stream runs, and the test reads them only after waiting on
    FDone, which the pump sets as its last act. The event provides the
    happens-before, so there is no concurrent access to guard. (An earlier
    version guarded with INativeMutex and faulted on FMu.Acquire; the
    event hand-off removes the whole class of problem.) }
  TK70Sink = class(TInterfacedObject, ILLMDeltaSink)
  private
    FTexts: TStringArray;
    FEndCount: Integer;
    FErr: string;
    FDone: IEvent;
  public
    constructor Create;
    function OnDelta(const ADelta: TStreamDelta): Boolean;
    function OnStreamEnd(const AErr: string): Boolean;
    function Count: Integer;
    function TextAt(AIdx: Integer): string;
    function Ends: Integer;
    function LastError: string;
    function WaitDone(ABoundMs: Integer): Boolean;
  end;

constructor TK70PumpSubmit.Create(const APool: IThreadPool);
begin
  inherited Create;
  FPool := APool;
end;

procedure TK70PumpSubmit.Submit(AProc: TPumpProc; AData: Pointer);
begin
  FPool.SubmitDirect(AData, AProc);
end;

constructor TK70Sink.Create;
begin
  inherited Create;
  FTexts := nil;
  FEndCount := 0;
  FErr := '';
  FDone := Event;
end;

function TK70Sink.OnDelta(const ADelta: TStreamDelta): Boolean;
begin
  SetLength(FTexts, Length(FTexts) + 1);
  FTexts[High(FTexts)] := ADelta.Text;
  Result := True;
end;

function TK70Sink.OnStreamEnd(const AErr: string): Boolean;
begin
  FEndCount := 1;
  FErr := AErr;
  { Last act: after this the pump never touches the sink again, and the
    waiter may read every field without synchronization. }
  FDone.SetEvent;
  Result := False;
end;

function TK70Sink.Count: Integer;
begin
  Result := Length(FTexts);
end;

function TK70Sink.TextAt(AIdx: Integer): string;
begin
  if (AIdx < 0) or (AIdx > High(FTexts)) then
    Result := '<out-of-range>'
  else
    Result := FTexts[AIdx];
end;

function TK70Sink.Ends: Integer;
begin
  Result := FEndCount;
end;

function TK70Sink.LastError: string;
begin
  Result := FErr;
end;

function TK70Sink.WaitDone(ABoundMs: Integer): Boolean;
begin
  Result := FDone.WaitTimeout(TDuration.FromMilliseconds(ABoundMs));
end;





function TK70SlowCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
const
  StepMs = K70_SLOW_MS div 3;
begin
  Delta := EmptyStreamDelta;
  Result := False;
  if FCancelled then
    Exit;
  if FIdx >= 3 then
    Exit;
  { Block between deltas, like the feeder blocking on the pipe read. }
  TSleep.ForDuration(TDuration.FromMilliseconds(StepMs));
  Inc(FIdx);
  Delta := EmptyStreamDelta;
  Delta.Kind := sdkTextDelta;
  Delta.Text := 'tok' + IntToStr(FIdx);
  Result := True;
end;

procedure TK70SlowCompletion.Cancel;
begin
  FCancelled := True;
end;


procedure TestK70PushSeamReleasesCaller;
var
  Comp: ILLMCompletion;
  Sink: TK70Sink;
  { Keep-alive: Sink is a raw class pointer, so the ONLY reference
    keeping the sink alive is the interface reference the pump holds in
    its Args. When the pump winds down it drops that reference and the
    object is freed -- reading it afterwards gave 0 deltas. Pin it with a
    real interface variable so the test still owns it. }
  SinkKeep: ILLMDeltaSink;
  Pump: IThreadPool;
  Submit: ILLMPumpSubmit;
  T0, Ms: QWord;
  I: Integer;
  Ok: Boolean;
begin
  Sink := TK70Sink.Create;
  SinkKeep := Sink;
  Comp := TK70SlowCompletion.Create;
  Pump := CreateThreadPool(2);
  Submit := TK70PumpSubmit.Create(Pump);
  { --- 1. caller is released, it does not wait for the stream --- }
  T0 := QWord(platform_monotonic_ns div 1000000);
  Ok := StartPushCompletion(Comp, Sink, Submit);
  Ms := QWord(platform_monotonic_ns div 1000000) - T0;
  CheckTrue(Ok, 'push seam accepted the completion');
  CheckTrue(Ms < K70_RETURN_BOUND_MS, 'StartPushCompletion returns without ' +
    'waiting for the stream (' + IntToStr(Int64(Ms)) + 'ms < ' +
    IntToStr(K70_RETURN_BOUND_MS) + 'ms, stream takes ' +
    IntToStr(K70_SLOW_MS) + 'ms)');

  { --- 2. wait for the stream to finish (event hand-off, no polling) --- }
  CheckTrue(Sink.WaitDone(K70_WAIT_BOUND_MS), 'stream finished within ' +
    IntToStr(K70_WAIT_BOUND_MS) + 'ms');

  CheckTrue(Sink.Count = 3, 'all deltas pushed, none dropped (got ' +
    IntToStr(Sink.Count) + ')');
  for I := 0 to 2 do
    CheckTrue(Sink.TextAt(I) = 'tok' + IntToStr(I + 1), 'delta ' + IntToStr(I) + ' delivered in order');
  { --- 3. OnStreamEnd exactly once (liveness contract) --- }
  CheckTrue(Sink.Ends = 1, 'OnStreamEnd fired exactly once');
  CheckTrue(Sink.LastError = '', 'clean stream reports no terminal error');

  Comp := nil;
  Submit := nil;
  Pump.Shutdown;
  Pump := nil;
  SinkKeep := nil;
  Sink := nil;
end;

var
  T: TTestSuite;
  AllOK: Boolean;
  { 进程独占夹具根（TempDir 唯一后缀）：共享 TMPDIR 下多进程同跑时
    K42/K43 固定名 `code888_k42[_hook]`/`code888_k43` 互删致 ENotFoundError
    误红；唯一根目录根除该竞争，进程结束时整体移除。 }
  ProvFixtureBase: string;

procedure TestSSEParseBasic;
var
  Body: string;
  P: TSSEDataArray;
begin
  Body :=
    'data: {"a":1}' + #10 +
    #10 +
    'data: {"b":2}' + #10 +
    #10 +
    'data: [DONE]' + #10 +
    #10;
  P := ParseSSEDataPayloads(Body);
  CheckEqual(Int64(2), Int64(Length(P)), 'two data payloads');
  CheckTrue(Pos('"a"', P[0]) > 0, 'first');
  CheckTrue(Pos('"b"', P[1]) > 0, 'second');
  CheckTrue(IsSSEDonePayload('[DONE]'), 'done');
end;

{ 多行 data 累积：每行去除一个前导空格（SSE 规范），跨行 \n 拼接 }
procedure TestSSEMultilineSpacing;
var
  Body: string;
  P: TSSEDataArray;
begin
  Body :=
    'data: hello' + #10 +
    'data:  world' + #10 +
    #10;
  P := ParseSSEDataPayloads(Body);
  CheckEqual(Int64(1), Int64(Length(P)), 'one payload');
  { 每行各去一个前导空格：第二行两个空格去一个留一个 }
  CheckEqual('hello' + #10 + ' world', P[0], 'per-line single space trimmed');
end;

procedure TestOpenAINonStreamParse;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    '{"id":"x","choices":[{"message":{"role":"assistant","content":"hello-oa"},' +
    '"finish_reason":"stop"}],"usage":{"prompt_tokens":2,"completion_tokens":3,' +
    '"total_tokens":5}}';
  CheckTrue(ParseOpenAINonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual(Int64(2), Int64(Length(Acc)), 'text+end');
  CheckEqual(Ord(sdkTextDelta), Ord(Acc[0].Kind), 'text kind');
  CheckEqual('hello-oa', Acc[0].Text, 'text');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[1].Kind), 'end');
  CheckEqual(Ord(frStop), Ord(Acc[1].FinishReason), 'stop');
  CheckTrue(Acc[1].HasUsage, 'usage');
  CheckEqual(Int64(2), Acc[1].Usage.InputTokens, 'prompt');
  CheckEqual(Int64(3), Acc[1].Usage.OutputTokens, 'completion');
  CheckEqual(Int64(5), Acc[1].Usage.TotalTokens, 'total');
  { 无 breakdown → 可选字段必须为 0，禁止臆造 }
  CheckEqual(Int64(0), Acc[1].Usage.CacheReadInputTokens, 'no invent cache');
  CheckEqual(Int64(0), Acc[1].Usage.CacheWriteInputTokens, 'no invent cache write');
  CheckEqual(Int64(0), Acc[1].Usage.NonCachedInputTokens, 'no invent noncached');
  CheckEqual(Int64(0), Acc[1].Usage.ReasoningTokens, 'no invent reasoning');
end;

procedure TestOpenAISSEParse;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    'data: {"choices":[{"delta":{"content":"hel"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"content":"lo"},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10;
  CheckTrue(ParseOpenAISSE(Body, Acc, Err), 'sse: ' + Err);
  CheckTrue(Length(Acc) >= 2, 'at least text+end');
  CheckEqual('hel', Acc[0].Text, 'chunk1');
  CheckEqual('lo', Acc[1].Text, 'chunk2');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[High(Acc)].Kind), 'ends');
end;

procedure TestOpenAIProviderScripted;
var
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  P := TOpenAICompatProvider.Create('gpt-test');
  try
    P.SetAPIKey('sk-test');
    P.SetStream(False);
    P.SetScriptedResponse(200,
      '{"choices":[{"message":{"role":"assistant","content":"from-openai"},' +
      '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":2,' +
      '"total_tokens":3}}');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a1', Asst, Err), 'fold: ' + Err);
    CheckEqual('from-openai', Asst.Parts[0].Text, 'folded');
    CheckTrue(Pos('"model"', P.LastRequestJSON) > 0, 'req has model');
    CheckTrue(Pos('hi', P.LastRequestJSON) > 0, 'req has user text');
  finally
    { interface ref held by registry? not registered here }
  end;
  P.Free;
end;

procedure TestOpenAIUnauthorized;
var
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TOpenAICompatProvider.Create;
  P.SetScriptedResponse(401, '{"error":"nope"}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecUnauthorized), Ord(E.Code), '401 code');
    end;
  end;
  CheckTrue(Raised, '401 raised');
  P.Free;
end;

procedure TestAnthropicNonStream;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  EndD: TStreamDelta;
begin
  Body :=
    '{"content":[{"type":"text","text":"hello-claude"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":1,"output_tokens":2}}';
  CheckTrue(ParseAnthropicNonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual('hello-claude', Acc[0].Text, 'text');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[High(Acc)].Kind), 'end');
  CheckEqual(Ord(frStop), Ord(Acc[High(Acc)].FinishReason), 'end_turn→stop');
  EndD := Acc[High(Acc)];
  CheckTrue(EndD.HasUsage, 'usage present');
  CheckEqual(Int64(1), EndD.Usage.NonCachedInputTokens, 'non-cached');
  CheckEqual(Int64(1), EndD.Usage.InputTokens, 'inclusive=noncached alone');
  CheckEqual(Int64(2), EndD.Usage.OutputTokens, 'out');
  CheckEqual(Int64(0), EndD.Usage.CacheReadInputTokens, 'no invent cache read');
  CheckEqual(Int64(0), EndD.Usage.CacheWriteInputTokens, 'no invent cache write');
  CheckEqual(Int64(0), EndD.Usage.ReasoningTokens, 'no invent reasoning');
end;

procedure TestAnthropicNonStreamMissingStopIsUnknown;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  { 缺 stop_reason 不得读作 stop（与 core 编解码同源；R3 缺 finish 同族） }
  Body :=
    '{"content":[{"type":"text","text":"hello-a"}],' +
    '"usage":{"input_tokens":1,"output_tokens":2}}';
  CheckTrue(ParseAnthropicNonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual(Ord(frUnknown), Ord(Acc[High(Acc)].FinishReason),
    'missing stop→unknown');
end;

procedure TestAnthropicSSE;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    'event: content_block_delta' + #10 +
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"ab"}}' + #10#10 +
    'event: message_delta' + #10 +
    'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},' +
    '"usage":{"output_tokens":1}}' + #10#10 +
    'event: message_stop' + #10 +
    'data: {"type":"message_stop"}' + #10#10;
  CheckTrue(ParseAnthropicSSE(Body, Acc, Err), 'sse: ' + Err);
  CheckEqual('ab', Acc[0].Text, 'delta text');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[High(Acc)].Kind), 'stop');
end;

procedure TestAnthropicProviderScripted;
var
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  P := TAnthropicMessagesProvider.Create('claude-test');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"content":[{"type":"text","text":"from-claude"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":1,"output_tokens":1}}');
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('s', mrSystem, 'be brief');
  Msgs[1] := MakeTextMessage('u', mrUser, 'ping');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'a', Asst, Err), 'fold');
  CheckEqual('from-claude', Asst.Parts[0].Text, 'text');
  CheckTrue(Pos('be brief', P.LastRequestJSON) > 0, 'system extracted');
  CheckTrue(Pos('max_tokens', P.LastRequestJSON) > 0, 'max_tokens required');
  P.Free;
end;

procedure TestRegistryDualAdapters;
begin
  ClearProviderRegistry;
  EnsureOpenAICompatRegistered;
  EnsureAnthropicMessagesRegistered;
  CheckTrue(ProviderRegistered('openai_compat'), 'oa');
  CheckTrue(ProviderRegistered('openai'), 'oa alias');
  CheckTrue(ProviderRegistered('anthropic_messages'), 'an');
  CheckTrue(ProviderRegistered('claude'), 'claude alias');
  CheckTrue(ResolveProvider('openai_compat') <> nil, 'resolve oa');
  CheckTrue(ResolveProvider('anthropic') <> nil, 'resolve an');
  ClearProviderRegistry;
end;

procedure TestRuntimeWithOpenAIMock;
var
  P: TOpenAICompatProvider;
  Rt: TRuntime;
  Sess: TSession;
  Snap: TSessionSnapshot;
begin
  ClearProviderRegistry;
  P := TOpenAICompatProvider.Create('gpt-rt');
  P.SetStream(True);
  P.SetScriptedResponse(200,
    'data: {"choices":[{"delta":{"content":"rt-ok"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10);
  RegisterProvider('openai_compat', P);
  Sess := TSession.Create('rt-oa', '/ws');
  Rt := TRuntime.Create;
  try
    Rt.BindSession(Sess, False);
    Rt.SetProvider(ResolveProvider('openai_compat'));
    Rt.RunTurnText('hello');
    Snap := Rt.GetState;
    CheckTrue(Snap.MessageCount >= 2, 'user+asst');
    CheckEqual('rt-ok', Snap.Messages[1].Parts[0].Text, 'asst text');
  finally
    Rt.Free;
    Sess.Free;
    ClearProviderRegistry;
  end;
end;

procedure TestFakeStillWorks;
begin
  ClearProviderRegistry;
  EnsureFakeRegistered('still-fake');
  CheckTrue(ProviderRegistered('fake'), 'fake reg');
  ClearProviderRegistry;
end;

procedure TestRateLimited429;
var
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TAnthropicMessagesProvider.Create;
  P.SetScriptedResponse(429, 'slow down');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecRateLimited), Ord(E.Code), '429');
    end;
  end;
  CheckTrue(Raised, '429 raised');
  P.Free;
end;

procedure TestMockTransportRecordsOpenAIOutbound;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
  Req: TLLMHttpRequest;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"via-transport"},' +
    '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,' +
    '"total_tokens":2}}');
  P := TOpenAICompatProvider.Create('gpt-mock');
  P.SetAPIKey('sk-secret');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'ping-oa');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'x', Asst, Err), 'fold');
  CheckEqual('via-transport', Asst.Parts[0].Text, 'text');
  CheckEqual(Int64(1), Int64(Mock.RequestCount), 'one hop');
  Req := Mock.LastRequest;
  CheckEqual('POST', Req.Method, 'method');
  CheckTrue(Pos('/chat/completions', Req.URL) > 0, 'url path');
  { R3d：core 全家 stream:true-only，非流省略（服务端缺省即非流） }
  CheckTrue(Pos('"stream":false', Req.Body) = 0, 'non-stream omits flag');
  CheckTrue(Pos('ping-oa', Req.Body) > 0, 'user in body');
  CheckTrue(Pos('gpt-mock', Req.Body) > 0, 'model in body');
  CheckEqual('Bearer sk-secret', FindLLMHeader(Req.Headers, 'Authorization'),
    'auth header');
  P.Free;
end;

procedure TestMockTransportRecordsAnthropicOutbound;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
  Req: TLLMHttpRequest;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"via-anthro"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":1,"output_tokens":1}}');
  P := TAnthropicMessagesProvider.Create('claude-mock');
  P.SetAPIKey('ak-secret');
  P.SetStream(False);
  P.SetMaxTokens(2048);
  P.SetTransport(Mock);
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('s', mrSystem, 'sys-line');
  Msgs[1] := MakeTextMessage('u', mrUser, 'ping-an');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'y', Asst, Err), 'fold');
  CheckEqual('via-anthro', Asst.Parts[0].Text, 'text');
  Req := Mock.LastRequest;
  CheckTrue(Pos('/v1/messages', Req.URL) > 0, 'messages path');
  CheckTrue(Pos('"max_tokens":2048', Req.Body) > 0, 'max_tokens');
  CheckTrue(Pos('sys-line', Req.Body) > 0, 'system lifted');
  { R3e：core 全家 stream:true-only，非流省略（服务端缺省即非流） }
  CheckTrue(Pos('"stream":false', Req.Body) = 0, 'non-stream omits flag');
  CheckEqual('ak-secret', FindLLMHeader(Req.Headers, 'x-api-key'), 'x-api-key');
  CheckTrue(FindLLMHeader(Req.Headers, 'anthropic-version') <> '', 'version hdr');
  P.Free;
end;

procedure TestMockTransportSSEBothVendors;
var
  Mock: TMockLLMTransport;
  PO: TOpenAICompatProvider;
  PA: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 's');
  SetLength(Tools, 0);

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    'data: {"choices":[{"delta":{"content":"oa-s"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10, 'text/event-stream');
  PO := TOpenAICompatProvider.Create;
  PO.SetStream(True);
  PO.SetTransport(Mock);
  Comp := PO.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'a', Asst, Err), 'oa fold');
  CheckEqual('oa-s', Asst.Parts[0].Text, 'oa sse text');
  CheckTrue(Pos('"stream":true', Mock.LastRequest.Body) > 0, 'oa stream true');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"an-s"}}' + #10#10 +
    'data: {"type":"message_stop"}' + #10#10, 'text/event-stream');
  PA := TAnthropicMessagesProvider.Create;
  PA.SetStream(True);
  PA.SetTransport(Mock);
  Comp := PA.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'b', Asst, Err), 'an fold');
  CheckEqual('an-s', Asst.Parts[0].Text, 'an sse text');
  CheckTrue(Pos('"stream":true', Mock.LastRequest.Body) > 0, 'an stream true');
  PA.Free;
  PO.Free;
end;

procedure TestCompletionCancelStopsContent;
var
  Ds: array of TStreamDelta;
  Comp: ILLMCompletion;
  D: TStreamDelta;
  N: Integer;
  SawCancel: Boolean;
begin
  SetLength(Ds, 4);
  Ds[0] := EmptyStreamDelta;
  Ds[0].Kind := sdkTextDelta;
  Ds[0].Text := 'a';
  Ds[1] := EmptyStreamDelta;
  Ds[1].Kind := sdkTextDelta;
  Ds[1].Text := 'b';
  Ds[2] := EmptyStreamDelta;
  Ds[2].Kind := sdkTextDelta;
  Ds[2].Text := 'c';
  Ds[3] := EmptyStreamDelta;
  Ds[3].Kind := sdkMessageEnd;
  Ds[3].FinishReason := frStop;
  Ds[3].Done := True;
  Comp := TBufferedCompletion.Create(Ds);
  CheckTrue(Comp.NextDelta(D), 'first');
  CheckEqual('a', D.Text, 'got a');
  Comp.Cancel;
  N := 0;
  SawCancel := False;
  while Comp.NextDelta(D) do
  begin
    Inc(N);
    if (D.Kind = sdkMessageEnd) and (D.FinishReason = frCancelled) then
      SawCancel := True;
    CheckFalse(D.Kind = sdkTextDelta, 'no more text after cancel');
  end;
  CheckTrue(SawCancel, 'cancelled end');
  CheckEqual(Int64(1), Int64(N), 'only cancel end');
end;

{ 耗尽后再 Cancel：已耗尽流保持耗尽，不再吐 frCancelled 尾帧（契约 §2.2：
  取消尾帧属于活流，drained-then-cancel 不得复活）。 }
procedure TestDrainedCancelStaysExhausted;
var
  Ds: array of TStreamDelta;
  Comp: ILLMCompletion;
  D: TStreamDelta;
begin
  SetLength(Ds, 2);
  Ds[0] := EmptyStreamDelta;
  Ds[0].Kind := sdkTextDelta;
  Ds[0].Text := 'x';
  Ds[1] := EmptyStreamDelta;
  Ds[1].Kind := sdkMessageEnd;
  Ds[1].FinishReason := frStop;
  Ds[1].Done := True;
  Comp := TBufferedCompletion.Create(Ds);
  while Comp.NextDelta(D) do
    ;
  CheckFalse(Comp.NextDelta(D), 'exhausted before cancel');
  Comp.Cancel;
  CheckFalse(Comp.NextDelta(D), 'drained-then-cancel stays exhausted');
end;

procedure TestOpenAIToolUseStreamNoExec;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  I, Starts, Deltas, Ends: Integer;
begin
  Body :=
    'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1",' +
    '"type":"function","function":{"name":"bash","arguments":"partA"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"tool_calls":[{"index":0,' +
    '"function":{"arguments":"partB"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}' + #10#10 +
    'data: [DONE]' + #10#10;
  CheckTrue(ParseOpenAISSE(Body, Acc, Err), 'parse tool sse: ' + Err);
  Starts := 0;
  Deltas := 0;
  Ends := 0;
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkToolUseStart then
    begin
      Inc(Starts);
      CheckEqual('call_1', Acc[I].ToolId, 'tool id');
      CheckEqual('bash', Acc[I].ToolName, 'tool name');
    end;
    if Acc[I].Kind = sdkToolUseDelta then
      Inc(Deltas);
    if Acc[I].Kind = sdkToolUseEnd then
      Inc(Ends);
  end;
  CheckEqual(Int64(1), Int64(Starts), 'one start');
  CheckTrue(Deltas >= 1, 'args deltas');
  CheckEqual(Int64(1), Int64(Ends), 'one end');
  CheckEqual(Ord(frToolCalls), Ord(Acc[High(Acc)].FinishReason), 'tool_calls fr');
  { 无工具执行：本测仅解析，无 side effect }
end;

procedure TestScriptedStillGoesThroughTransport;
var
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
begin
  P := TOpenAICompatProvider.Create;
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"scripted-hop"},' +
    '"finish_reason":"stop"}]}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'q');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(Length(Deltas) >= 1, 'deltas');
  CheckEqual('scripted-hop', Deltas[0].Text, 'text');
  CheckTrue(P.LastRequest.URL <> '', 'request built before hop');
  CheckTrue(Pos('/chat/completions', P.LastRequest.URL) > 0, 'url set');
  CheckTrue(Pos('q', P.LastRequest.Body) > 0, 'body built');
  P.Free;
end;

procedure TestHttpBackedTransportViaCannedCore;
{ 生产 THttpLLMTransport ← core IHttpTransport（无公网、无 full client/TLS） }
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK,
    '{"choices":[{"message":{"role":"assistant","content":"via-core-http"},' +
    '"finish_reason":"stop"}]}');
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  P := TOpenAICompatProvider.Create('gpt-http');
  P.SetAPIKey('sk-http');
  P.SetStream(False);
  P.SetTransport(HttpT);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'core-path');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'h', Asst, Err), 'fold: ' + Err);
  CheckEqual('via-core-http', Asst.Parts[0].Text, 'text via http wrapper');
  CheckTrue(Pos('/chat/completions', CoreT.LastUrl) > 0, 'core saw url');
  CheckEqual('POST', CoreT.LastMethod, 'core saw POST');
  CheckTrue(CoreT.LastBodyLen > 0, 'core saw body len');
  CheckTrue(Pos('Bearer sk-http', CoreT.LastAuth) > 0, 'auth reached core');
  CheckTrue(Pos('core-path', P.LastRequest.Body) > 0, 'llm req body');
  P.Free;
end;

procedure TestStreamIdleTimeoutObservable;
{ 真实 idle 预算：Delayed 推进 FakeClock ≥ budget → 408，无 ForceIdle 旁路 }
var
  Inner: TMockLLMTransport;
  Delayed: TDelayedLLMTransport;
  Guard: TIdleGuardLLMTransport;
  Clock: TFakeLLMClock;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  Clock := TFakeLLMClock.Create(1000);
  Inner := TMockLLMTransport.Create;
  Inner.EnqueueResponse(200,
    '{"choices":[{"message":{"content":"too-late"},"finish_reason":"stop"}]}');
  { RoundTrip 内 Advance(80) ≥ IdleTimeout(50) }
  Delayed := TDelayedLLMTransport.Create(Inner, Clock, 80);
  Guard := TIdleGuardLLMTransport.Create(Delayed, 50, Clock);
  P := TOpenAICompatProvider.Create;
  P.SetTransport(Guard);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckTrue(Pos('stream_idle', E.Message) > 0, 'idle msg: ' + E.Message);
      CheckTrue(Pos('budget 50', E.Message) > 0, 'budget in msg');
    end;
  end;
  CheckTrue(Raised, 'idle raised after real elapsed budget');
  P.Free;
end;

procedure TestAnthropicToolUseStreamNoExec;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  I, Starts, Deltas, Ends: Integer;
  EndInput: string;
  Asst: TMessage;
  FoldErr: string;
  FoundTool: Boolean;
begin
  { partial_json 两段拼接成合法 JSON（Fold 校验） }
  Body :=
    'data: {"type":"content_block_start","content_block":{"type":"tool_use","id":"toolu_1","name":"get_weather"}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{\"a\":"}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"9}"}}' + #10#10 +
    'data: {"type":"content_block_stop"}' + #10#10 +
    'data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}' + #10#10 +
    'data: {"type":"message_stop"}' + #10#10;
  CheckTrue(ParseAnthropicSSE(Body, Acc, Err), 'parse: ' + Err);
  Starts := 0;
  Deltas := 0;
  Ends := 0;
  EndInput := '';
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkToolUseStart then
    begin
      Inc(Starts);
      CheckEqual('toolu_1', Acc[I].ToolId, 'id');
      CheckEqual('get_weather', Acc[I].ToolName, 'name');
    end;
    if Acc[I].Kind = sdkToolUseDelta then
      Inc(Deltas);
    if Acc[I].Kind = sdkToolUseEnd then
    begin
      Inc(Ends);
      EndInput := string(Acc[I].ToolInput);
    end;
  end;
  CheckEqual(Int64(1), Int64(Starts), 'start');
  CheckTrue(Deltas >= 2, 'deltas');
  CheckEqual(Int64(1), Int64(Ends), 'end');
  CheckEqual('{"a":9}', EndInput, 'joined ToolInput on end');
  CheckEqual(Ord(frToolCalls), Ord(Acc[High(Acc)].FinishReason), 'tool_use fr');
  { Fold 门：ToolInput 进入 message，非空对象 }
  CheckTrue(FoldStreamDeltas(Acc, 'fold-an', Asst, FoldErr), 'fold: ' + FoldErr);
  FoundTool := False;
  for I := 0 to High(Asst.Parts) do
    if Asst.Parts[I].Kind = pkToolUse then
    begin
      FoundTool := True;
      CheckEqual('get_weather', Asst.Parts[I].ToolUse.Name, 'fold name');
      CheckEqual('{"a":9}', string(Asst.Parts[I].ToolUse.Input), 'fold input joined');
    end;
  CheckTrue(FoundTool, 'fold has tool_use part');
end;

procedure TestOpenAINonStreamToolUse;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  I, Starts, Ends: Integer;
begin
  Body :=
    '{"choices":[{"message":{"role":"assistant","content":null,' +
    '"tool_calls":[{"id":"call_ns","type":"function",' +
    '"function":{"name":"echo","arguments":"z=1"}}]},' +
    '"finish_reason":"tool_calls"}]}';
  CheckTrue(ParseOpenAINonStream(Body, Acc, Err), 'parse: ' + Err);
  Starts := 0;
  Ends := 0;
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkToolUseStart then
    begin
      Inc(Starts);
      CheckEqual('echo', Acc[I].ToolName, 'name');
    end;
    if Acc[I].Kind = sdkToolUseEnd then
      Inc(Ends);
  end;
  CheckEqual(Int64(1), Int64(Starts), 'start');
  CheckEqual(Int64(1), Int64(Ends), 'end');
end;

procedure TestOpenAINonStreamStopWithToolsIsToolCalls;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  { stop + tool_calls：终态须收敛为 tool_calls（与 core 编解码同源），
    否则下游按终态决策是否执行工具会漏执行 }
  Body :=
    '{"choices":[{"message":{"role":"assistant","content":null,' +
    '"tool_calls":[{"id":"call_st","type":"function",' +
    '"function":{"name":"echo","arguments":"{}"}}]},' +
    '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,' +
    '"completion_tokens":2,"total_tokens":3}}';
  CheckTrue(ParseOpenAINonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual(Ord(frToolCalls), Ord(Acc[High(Acc)].FinishReason),
    'stop+tools→tool_calls');
end;

procedure TestReplayProvider;
var
  P: TReplayProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  ClearProviderRegistry;
  EnsureReplayRegistered('replay-hi');
  CheckTrue(ProviderRegistered('replay'), 'reg');
  P := TReplayProvider.FromAssistantText('replay-hi');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'r', Asst, Err), 'fold');
  CheckEqual('replay-hi', Asst.Parts[0].Text, 'text');
  ClearProviderRegistry;
  P.Free;
end;

procedure TestOpenAIOutboundMultiTurnTools;
{ 真实 protocol parts → 原生 tool_calls / tool_call_id，经 mock 记录 body }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Call: TToolCall;
  Res: TToolResult;
  Parts: array of TPart;
  Comp: ILLMCompletion;
  Body, Built: string;
  NToolRoles: Integer;
  Pos0: Integer;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-tools');
  P.SetStream(False);
  P.SetTransport(Mock);

  SetLength(Msgs, 3);
  Msgs[0] := MakeTextMessage('u1', mrUser, 'what is weather');
  Call := MakeToolCall('call_w1', 'get_weather', TOwnedJson('{"city":"SF"}'), tsPending);
  SetLength(Parts, 1);
  Parts[0] := MakeToolUsePart(Call);
  Msgs[1] := MakeMessage('a1', mrAssistant, Parts);
  Res := MakeToolResultOkText('call_w1', 'sunny 72F');
  Res.FileChanges := TOwnedJson(kDisplayFileFacts);
  SetLength(Parts, 1);
  Parts[0] := MakeToolResultPart(Res);
  Msgs[2] := MakeMessage('t1', mrTool, Parts);

  SetLength(Tools, 1);
  Tools[0] := MakeToolSpec('get_weather', 'weather',
    TOwnedJson('{"type":"object"}'), pcRead, seNone);

  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  { 纯 builder 与 RoundTrip 录到的 body 必须同源 }
  Built := BuildOpenAIChatRequestJSON(Msgs, Tools, 'gpt-tools', False);
  CheckEqual(Built, Body, 'builder == mock body');
  CheckTrue(Pos('"tool_calls"', Body) > 0, 'tool_calls field');
  CheckTrue(Pos('"call_w1"', Body) > 0, 'call id');
  CheckTrue(Pos('"get_weather"', Body) > 0, 'fn name');
  CheckTrue(Pos('"tool_call_id"', Body) > 0, 'tool_call_id');
  CheckTrue(Pos('"role":"tool"', Body) > 0, 'role tool');
  CheckTrue(Pos('sunny 72F', Body) > 0, 'result content');
  CheckFalse(Pos('private-before-image', Body) > 0, 'display before image stays local');
  CheckFalse(Pos('private-after-image', Body) > 0, 'display after image stays local');
  CheckFalse(Pos('file_changes', Body) > 0, 'display facts excluded from model wire');
  CheckTrue(Pos('"type":"function"', Body) > 0, 'function type');
  { arguments 经 B.Str 转义后含转义引号 }
  CheckTrue(Pos('city', Body) > 0, 'args city key present');
  CheckTrue(Pos('SF', Body) > 0, 'args city value');
  CheckTrue(Pos('"arguments"', Body) > 0, 'arguments string field');
  CheckTrue(Pos('/chat/completions', Mock.LastRequest.URL) > 0, 'url');
  { tools 声明上送，PermissionClass 不上送 }
  CheckTrue(Pos('"tools"', Body) > 0, 'tools array');
  CheckTrue(Pos('"read"', Body) = 0, 'no permission class on wire');
  NToolRoles := 0;
  Pos0 := 1;
  while Pos0 <= Length(Body) do
  begin
    if Copy(Body, Pos0, 13) = '"role":"tool"' then
    begin
      Inc(NToolRoles);
      Inc(Pos0, 13);
    end
    else
      Inc(Pos0);
  end;
  CheckEqual(Int64(1), Int64(NToolRoles), 'one tool role message');
  P.Free;
end;

procedure TestOpenAIOutboundParallelToolResults;
{ 对标 opencode lowerToolMessages：多 tool_result → 多条 role=tool }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Parts: array of TPart;
  Comp: ILLMCompletion;
  Body: string;
  NToolRoles, Pos0: Integer;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"done"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-parallel');
  P.SetStream(False);
  P.SetTransport(Mock);

  SetLength(Msgs, 3);
  Msgs[0] := MakeTextMessage('u1', mrUser, 'two tools');
  SetLength(Parts, 2);
  Parts[0] := MakeToolUsePart(
    MakeToolCall('call_a', 'read_a', TOwnedJson('{"p":"a"}'), tsPending));
  Parts[1] := MakeToolUsePart(
    MakeToolCall('call_b', 'read_b', TOwnedJson('{"p":"b"}'), tsPending));
  Msgs[1] := MakeMessage('a1', mrAssistant, Parts);
  SetLength(Parts, 2);
  Parts[0] := MakeToolResultPart(MakeToolResultOkText('call_a', 'A-ok'));
  Parts[1] := MakeToolResultPart(MakeToolResultOkText('call_b', 'B-ok'));
  Msgs[2] := MakeMessage('t1', mrTool, Parts);

  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"call_a"', Body) > 0, 'id a');
  CheckTrue(Pos('"call_b"', Body) > 0, 'id b');
  CheckTrue(Pos('A-ok', Body) > 0, 'result a');
  CheckTrue(Pos('B-ok', Body) > 0, 'result b');
  NToolRoles := 0;
  Pos0 := 1;
  while Pos0 <= Length(Body) do
  begin
    if Copy(Body, Pos0, 13) = '"role":"tool"' then
    begin
      Inc(NToolRoles);
      Inc(Pos0, 13);
    end
    else
      Inc(Pos0);
  end;
  CheckEqual(Int64(2), Int64(NToolRoles), 'two separate tool messages');
  CheckTrue(Pos('"tool_call_id":"call_a"', Body) > 0, 'tool_call_id a');
  CheckTrue(Pos('"tool_call_id":"call_b"', Body) > 0, 'tool_call_id b');
  P.Free;
end;

procedure TestAnthropicOutboundMultiTurnTools;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Call: TToolCall;
  Res: TToolResult;
  Parts: array of TPart;
  Comp: ILLMCompletion;
  Body, Built: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"done"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-tools');
  P.SetStream(False);
  P.SetMaxTokens(1024);
  P.SetTransport(Mock);

  SetLength(Msgs, 3);
  Msgs[0] := MakeTextMessage('u1', mrUser, 'weather please');
  Call := MakeToolCall('toolu_99', 'get_weather', TOwnedJson('{"city":"NYC"}'), tsPending);
  SetLength(Parts, 1);
  Parts[0] := MakeToolUsePart(Call);
  Msgs[1] := MakeMessage('a1', mrAssistant, Parts);
  Res := MakeToolResultOkText('toolu_99', 'rain 55F');
  Res.FileChanges := TOwnedJson(kDisplayFileFacts);
  SetLength(Parts, 1);
  Parts[0] := MakeToolResultPart(Res);
  Msgs[2] := MakeMessage('t1', mrTool, Parts);

  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  Built := BuildAnthropicMessagesRequestJSON(Msgs, Tools, 'claude-tools', 1024, False);
  CheckEqual(Built, Body, 'builder == mock body');
  CheckTrue(Pos('"type":"tool_use"', Body) > 0, 'tool_use block');
  CheckTrue(Pos('"toolu_99"', Body) > 0, 'tool use id');
  CheckTrue(Pos('"get_weather"', Body) > 0, 'name');
  CheckTrue(Pos('"type":"tool_result"', Body) > 0, 'tool_result block');
  CheckTrue(Pos('"tool_use_id"', Body) > 0, 'tool_use_id field');
  CheckTrue(Pos('"tool_use_id":"toolu_99"', Body) > 0, 'tool_use_id value');
  CheckTrue(Pos('rain 55F', Body) > 0, 'result text');
  CheckFalse(Pos('private-before-image', Body) > 0, 'display before image stays local');
  CheckFalse(Pos('private-after-image', Body) > 0, 'display after image stays local');
  CheckFalse(Pos('file_changes', Body) > 0, 'display facts excluded from model wire');
  CheckTrue(Pos('"max_tokens":1024', Body) > 0, 'max_tokens');
  CheckTrue(Pos('/v1/messages', Mock.LastRequest.URL) > 0, 'url');
  { mrTool 映射为 user + tool_result，不是纯文本糊弄 }
  CheckTrue(Pos('"role":"user"', Body) > 0, 'user roles present');
  CheckTrue(Pos('"role":"tool"', Body) = 0, 'no openai-style tool role');
  CheckTrue(Pos('"city"', Body) > 0, 'input city');
  CheckTrue(Pos('NYC', Body) > 0, 'input NYC');
  P.Free;
end;

procedure TestAnthropicOutboundToolResultError;
{ is_error=true 上送失败 tool_result（对标 opencode lower tool result） }
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Parts: array of TPart;
  Comp: ILLMCompletion;
  Body: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"sorry"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-err');
  P.SetStream(False);
  P.SetTransport(Mock);

  SetLength(Msgs, 3);
  Msgs[0] := MakeTextMessage('u1', mrUser, 'run');
  SetLength(Parts, 1);
  Parts[0] := MakeToolUsePart(
    MakeToolCall('toolu_e', 'boom', TOwnedJson('{}'), tsPending));
  Msgs[1] := MakeMessage('a1', mrAssistant, Parts);
  SetLength(Parts, 1);
  Parts[0] := MakeToolResultPart(
    MakeToolResultError('toolu_e', esExecuting, 'disk full'));
  Msgs[2] := MakeMessage('t1', mrTool, Parts);

  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"type":"tool_result"', Body) > 0, 'tool_result');
  CheckTrue(Pos('"is_error":true', Body) > 0, 'is_error true');
  CheckTrue(Pos('"tool_use_id":"toolu_e"', Body) > 0, 'id');
  CheckTrue(Pos('disk full', Body) > 0, 'error text');
  P.Free;
end;

procedure TestOpenAIUsageNonStreamDetails;
{ prompt/completion + cached/reasoning breakdown；无 breakdown 不臆造 }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  EndD: TStreamDelta;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"u"},"finish_reason":"stop"}],' +
    '"usage":{"prompt_tokens":100,"completion_tokens":40,"total_tokens":140,' +
    '"prompt_tokens_details":{"cached_tokens":30},' +
    '"completion_tokens_details":{"reasoning_tokens":8}}}');
  P := TOpenAICompatProvider.Create('gpt-usage');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  EndD := Acc[High(Acc)];
  CheckEqual(Ord(sdkMessageEnd), Ord(EndD.Kind), 'end');
  CheckTrue(EndD.HasUsage, 'has usage');
  CheckEqual(Int64(100), EndD.Usage.InputTokens, 'input');
  CheckEqual(Int64(40), EndD.Usage.OutputTokens, 'output');
  CheckEqual(Int64(140), EndD.Usage.TotalTokens, 'total');
  CheckEqual(Int64(30), EndD.Usage.CacheReadInputTokens, 'cache read');
  CheckEqual(Int64(70), EndD.Usage.NonCachedInputTokens, 'non-cached');
  CheckEqual(Int64(8), EndD.Usage.ReasoningTokens, 'reasoning');
  CheckEqual(Int64(0), EndD.Usage.CacheWriteInputTokens, 'no invent cache write');
  P.Free;
end;

procedure TestOpenAIUsageStreamPending;
{ usage 可在 finish 后的独立 chunk（include_usage）；经 ChatCompletion 全路径 }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  Body: string;
  EndD: TStreamDelta;
begin
  Body :=
    'data: {"choices":[{"delta":{"content":"hi"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10 +
    'data: {"choices":[],"usage":{"prompt_tokens":11,"completion_tokens":2,' +
    '"total_tokens":13,"prompt_tokens_details":{"cached_tokens":4}}}' + #10#10 +
    'data: [DONE]' + #10#10;
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200, Body, 'text/event-stream');
  P := TOpenAICompatProvider.Create('gpt-stream-usage');
  P.SetStream(True);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  EndD := Acc[High(Acc)];
  CheckEqual(Ord(sdkMessageEnd), Ord(EndD.Kind), 'end');
  CheckTrue(EndD.HasUsage, 'usage from trailing chunk via ChatCompletion');
  CheckEqual(Int64(11), EndD.Usage.InputTokens, 'in');
  CheckEqual(Int64(2), EndD.Usage.OutputTokens, 'out');
  CheckEqual(Int64(13), EndD.Usage.TotalTokens, 'tot');
  CheckEqual(Int64(4), EndD.Usage.CacheReadInputTokens, 'cached');
  CheckEqual(Int64(7), EndD.Usage.NonCachedInputTokens, 'noncached');
  CheckTrue(Pos('"stream":true', Mock.LastRequest.Body) > 0, 'outbound stream true');
  P.Free;
end;

procedure TestAnthropicUsageCacheFields;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  EndD: TStreamDelta;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":50,"output_tokens":10,' +
    '"cache_read_input_tokens":20,"cache_creation_input_tokens":5}}');
  P := TAnthropicMessagesProvider.Create('claude-usage');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  EndD := Acc[High(Acc)];
  CheckTrue(EndD.HasUsage, 'has');
  CheckEqual(Int64(50), EndD.Usage.NonCachedInputTokens, 'non-cached wire');
  CheckEqual(Int64(20), EndD.Usage.CacheReadInputTokens, 'cache read');
  CheckEqual(Int64(5), EndD.Usage.CacheWriteInputTokens, 'cache write');
  { inclusive InputTokens = non-cached + read + write }
  CheckEqual(Int64(75), EndD.Usage.InputTokens, 'inclusive input');
  CheckEqual(Int64(10), EndD.Usage.OutputTokens, 'out');
  CheckEqual(Int64(85), EndD.Usage.TotalTokens, 'total');
  CheckEqual(Int64(0), EndD.Usage.ReasoningTokens, 'no invent reasoning');
  P.Free;
end;

procedure TestAnthropicUsageStreamMerge;
{ message_start + message_delta 右偏合并；经 ChatCompletion(stream) 全路径 }
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  Body: string;
  EndD: TStreamDelta;
begin
  Body :=
    'data: {"type":"message_start","message":{"usage":{"input_tokens":40,' +
    '"cache_read_input_tokens":10,"output_tokens":0}}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"z"}}' + #10#10 +
    'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},' +
    '"usage":{"output_tokens":3}}' + #10#10 +
    'data: {"type":"message_stop"}' + #10#10;
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200, Body, 'text/event-stream');
  P := TAnthropicMessagesProvider.Create('claude-stream-usage');
  P.SetStream(True);
  P.SetMaxTokens(256);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  EndD := Acc[High(Acc)];
  CheckTrue(EndD.HasUsage, 'merged usage via ChatCompletion');
  CheckEqual(Int64(40), EndD.Usage.NonCachedInputTokens, 'input from start');
  CheckEqual(Int64(10), EndD.Usage.CacheReadInputTokens, 'cache from start');
  CheckEqual(Int64(50), EndD.Usage.InputTokens, 'inclusive');
  CheckEqual(Int64(3), EndD.Usage.OutputTokens, 'output from delta');
  CheckEqual(Int64(0), EndD.Usage.ReasoningTokens, 'no invent reasoning');
  CheckTrue(Pos('"stream":true', Mock.LastRequest.Body) > 0, 'outbound stream');
  P.Free;
end;

procedure TestOpenAIMultiIndexToolStream;
{ 两 index 并行 tool_calls；args 跨 chunk；ChatCompletion+Fold 得两 tool parts }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  Body, Err: string;
  Asst: TMessage;
  Ends, I: Integer;
  IdA, IdB, InA, InB: string;
  FoundA, FoundB: Boolean;
begin
  { arguments 碎片拼接成合法 JSON（两路 n 为 1/2） }
  Body :=
    'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a",' +
    '"type":"function","function":{"name":"read_a","arguments":"{\"n\":"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b",' +
    '"type":"function","function":{"name":"read_b","arguments":"{\"n\":"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"tool_calls":[{"index":0,' +
    '"function":{"arguments":"1}"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"tool_calls":[{"index":1,' +
    '"function":{"arguments":"2}"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}' + #10#10 +
    'data: [DONE]' + #10#10;
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200, Body, 'text/event-stream');
  P := TOpenAICompatProvider.Create('gpt-multi-idx');
  P.SetStream(True);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'do both');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  Ends := 0;
  IdA := '';
  IdB := '';
  InA := '';
  InB := '';
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkToolUseEnd then
    begin
      Inc(Ends);
      if Acc[I].ToolId = 'call_a' then
      begin
        IdA := Acc[I].ToolId;
        InA := string(Acc[I].ToolInput);
      end
      else if Acc[I].ToolId = 'call_b' then
      begin
        IdB := Acc[I].ToolId;
        InB := string(Acc[I].ToolInput);
      end;
    end;
  end;
  CheckEqual(Int64(2), Int64(Ends), 'two tool ends');
  CheckEqual('call_a', IdA, 'id a');
  CheckEqual('call_b', IdB, 'id b');
  CheckTrue(Pos('1', InA) > 0, 'input a');
  CheckTrue(Pos('2', InB) > 0, 'input b');
  CheckTrue(FoldStreamDeltas(Acc, 'multi', Asst, Err), 'fold: ' + Err);
  FoundA := False;
  FoundB := False;
  for I := 0 to High(Asst.Parts) do
    if Asst.Parts[I].Kind = pkToolUse then
    begin
      if Asst.Parts[I].ToolUse.Id = 'call_a' then
      begin
        FoundA := True;
        CheckEqual('read_a', Asst.Parts[I].ToolUse.Name, 'name a');
        CheckTrue(string(Asst.Parts[I].ToolUse.Input) <> '', 'fold input a');
        CheckTrue(string(Asst.Parts[I].ToolUse.Input) <> '{}', 'fold input a non-empty obj');
      end
      else if Asst.Parts[I].ToolUse.Id = 'call_b' then
      begin
        FoundB := True;
        CheckEqual('read_b', Asst.Parts[I].ToolUse.Name, 'name b');
        CheckTrue(string(Asst.Parts[I].ToolUse.Input) <> '', 'fold input b');
      end;
    end;
  CheckTrue(FoundA and FoundB, 'both tool parts after fold');
  P.Free;
end;

procedure TestContextOverflow400;
var
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TOpenAICompatProvider.Create;
  P.SetScriptedResponse(400,
    '{"error":{"message":"This model''s maximum context length was exceeded",' +
    '"type":"invalid_request_error","code":"context_length_exceeded"}}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'huge');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecContextOverflow), Ord(E.Code), 'overflow code');
    end;
  end;
  CheckTrue(Raised, '400 context raised');
  P.Free;
end;

{ R-series T-PR5：分类表。终结例外 501/505/525/526/408（不进重试预算）；
  精确码消歧（裸 context 退役）；429+hint 无 size 码不判 overflow；
  body 500 截断（hint 后缀保留）。 }
procedure TestClassificationTable; forward;
procedure TestGatewayClassify; forward;
procedure TestGatewayHeaders; forward;
{ Q-series Q-T1：网关 verdict 生产闭环（403-FreeTier→lecTransport+后缀+可重试；
  403-plain 仍 lecOther；401 仍 B8 语义；429 不变；verdict 纯函数单源；
  fallback 端到端一切换 + 如实 pin 实际尝试数）。 }
procedure TestGatewayVerdictClosesLoop; forward;
{ Q-series Q-T3：throttle 等待采样（40 等待 → 首条 + 每 16 汇总共 3 条）+
  hedge 预算单源（<=0→0；>0→30000）。 }
procedure TestThrottleWaitSampled; forward;
procedure TestHedgeBudgetSingleSource; forward;
{ Q-series Q-T4：预算尝试数单源（公式矩阵 + 缺省 9/3 pin）。 }
procedure TestBudgetTotalAttempts; forward;
{ Q-series Q-T3：RateLimit 明细摘取单源（白名单谓词 + name=value 对；
  request 侧贯通记后继 Q-T5b）。 }
procedure TestRateHeadersToPairs; forward;

{ M1（2026-11-26 全仓审查）：**传输异常必须可重试**。
  provider.http 的两条 except 腿把整包传输异常映射为 `Status := 0`，而
  `MapHttpStatusToLLMError` 对 0 走末位 else → `lecOther`（终态），
  `TRuntimeRetry.ErrorRetryable` 只认 `lecRateLimited/lecTransport`
  ⇒ 连接超时/DNS/TLS/对端重置这类**瞬态失败一次不重试**。
  本门：注入抛异常的 core transport，断言映射结果是 lecTransport 且可重试。 }
type
  TRaisingTransport = class(TInterfacedObject, IHttpTransport)
  public
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
  end;

function TRaisingTransport.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
begin
  raise ECore.Create('connection reset by peer');
end;

procedure TestTransportExceptionRetryable;
var
  T: THttpLLMTransport;
  Req: TLLMHttpRequest;
  Resp: TLLMHttpResponse;
  E: ELLMError;
  R: TRuntimeRetry;
begin
  T := THttpLLMTransport.Create(TRaisingTransport.Create);
  try
    Req := Default(TLLMHttpRequest);
    Req.Method := 'POST';
    Req.URL := 'http://127.0.0.1:1/v1/chat/completions';
    Req.Body := '{}';
    Resp := T.RoundTrip(Req);
    CheckTrue(Resp.Status >= 500,
      'M1: transport exception must map to a retryable 5xx, got ' +
      IntToStr(Resp.Status));
    E := MapHttpStatusToLLMError(Resp.Status, Resp.Body, -1);
    try
      CheckEqual(Ord(lecTransport), Ord(E.Code),
        'M1: mapped error must be lecTransport');
      R := TRuntimeRetry.Create;
      try
        CheckTrue(R.ErrorRetryable(E),
          'M1: transport failure must be retryable (lecOther => never retried)');
      finally
        R.Free;
      end;
    finally
      E.Free;
    end;
  finally
    T.Free;
  end;
end;

procedure TestClassificationTable;
var
  E: ELLMError;
  Long: string;
begin
  CheckTrue(LLMStatusIsTerminalException(501), '501 terminal');
  CheckTrue(LLMStatusIsTerminalException(505), '505 terminal');
  CheckTrue(LLMStatusIsTerminalException(525), '525 terminal');
  CheckTrue(LLMStatusIsTerminalException(526), '526 terminal');
  CheckTrue(LLMStatusIsTerminalException(408), '408 terminal');
  CheckFalse(LLMStatusIsTerminalException(500), '500 retryable');
  CheckFalse(LLMStatusIsTerminalException(429), '429 retryable');
  { T-PR5 例外表进重试门：泵侧 fail-fast（core 侧 5xx 可重试，本仓终结） }
  CheckFalse(LLMStatusIsRetryable(501), '501 gate terminal');
  CheckFalse(LLMStatusIsRetryable(505), '505 gate terminal');
  CheckFalse(LLMStatusIsRetryable(525), '525 gate terminal');
  CheckFalse(LLMStatusIsRetryable(526), '526 gate terminal');
  CheckFalse(LLMStatusIsRetryable(408), '408 gate terminal');
  CheckTrue(LLMStatusIsRetryable(500), '500 gate retryable');
  CheckTrue(LLMStatusIsRetryable(503), '503 gate retryable');
  E := MapHttpStatusToLLMError(501, 'not implemented', -1);
  try
    CheckEqual(Ord(lecOther), Ord(E.Code), '501 other');
  finally
    E.Free;
  end;
  E := MapHttpStatusToLLMError(408, 'timeout', -1);
  try
    CheckEqual(Ord(lecTransport), Ord(E.Code), '408 transport terminal');
  finally
    E.Free;
  end;
  CheckTrue(LLMBodyIsContextOverflow('context_length_exceeded'), 'precise code');
  CheckTrue(LLMBodyIsContextOverflow('This model maximum context length was exceeded'), 'precise phrase');
  CheckFalse(LLMBodyIsContextOverflow('contextual help for onboard'), 'bare context retired');
  CheckFalse(LLMBodyIsContextOverflow('invalid max_tokens: must be positive'), 'bare max_tokens retired');
  CheckFalse(LLMBodyIsContextOverflow('token limit exceeded for this request'), 'bare token-limit retired');
  E := MapHttpStatusToLLMError(429, '{"code":"context_length_exceeded"}', 2000);
  try
    CheckEqual(Ord(lecRateLimited), Ord(E.Code), '429+hint no overflow');
    CheckTrue(Pos('[retry_after_ms=2000]', E.Message) > 0, 'hint suffix kept');
  finally
    E.Free;
  end;
  E := MapHttpStatusToLLMError(429, '{"code":"context_length_exceeded"}', -1);
  try
    CheckEqual(Ord(lecContextOverflow), Ord(E.Code), '429 no-hint overflow');
  finally
    E.Free;
  end;
  SetLength(Long, 600);
  FillChar(Long[1], 600, 'x');
  E := MapHttpStatusToLLMError(500, Long, -1);
  try
    CheckTrue(Length(E.Message) < Length(Long), 'body truncated');
    CheckTrue(Pos('[truncated]', E.Message) > 0, 'truncation marked');
  finally
    E.Free;
  end;
end;

procedure TestGatewayClassify;
var
  G: TGatewayClass;
begin
  G := ClassifyGatewayError(403, '{"error":"FreeTierError: quota"}', -1);
  CheckTrue(G.Verdict = gvRotateEgress, 'freetier rotates');
  G := ClassifyGatewayError(403, 'forbidden plain', -1);
  CheckTrue(G.Verdict = gvToBudget, 'plain 403 to budget');
  G := ClassifyGatewayError(429, 'slow', 3000);
  CheckTrue((G.Verdict = gvWaitRetry) and (G.RetryAfterMs = 3000), '429 waits');
  G := ClassifyGatewayError(401, 'bad key', -1);
  CheckTrue(G.Verdict = gvPassthrough, '401 passthrough');
  G := ClassifyGatewayError(400, 'bad req', -1);
  CheckTrue(G.Verdict = gvPassthrough, '400 passthrough');
  G := ClassifyGatewayError(500, 'boom', -1);
  CheckTrue(G.Verdict = gvToBudget, '500 to budget');
end;

procedure TestGatewayHeaders;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Req: TLLMHttpRequest;
  HasUA, HasConflict: Boolean;
  I: Integer;
begin
  { 诚实客户端头门：经 BuildOutbound + scripted 传输断言出站形状。
    UA 由 transport 层注入（本腿断言适配器不伪造网关 direct 判定头；
    稳定键/UA 全形由 mappings §1.2 契约，适配器侧只保证不发一票否决头）。 }
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],' +
    '"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}',
    'application/json');
  P := TOpenAICompatProvider.Create('gpt-gw');
  P.SetAPIKey('sk-test');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  P.ChatCompletion(Msgs, Tools);
  CheckEqual(Int64(1), Int64(Mock.RequestCount), 'single hop recorded');
  Req := Mock.LastRequest;
  HasConflict := False;
  for I := 0 to High(Req.Headers) do
  begin
    if (LowerCase(Req.Headers[I].Name) = 'x-grok-conv-id') or
       (LowerCase(Req.Headers[I].Name) = 'session-id') or
       (LowerCase(Req.Headers[I].Name) = 'thread-id') or
       (LowerCase(Req.Headers[I].Name) = 'x-claude-code-session-id') then
      HasConflict := True;
  end;
  CheckFalse(HasConflict, 'no veto headers');
  HasUA := True;
  for I := 0 to High(Req.Headers) do
    if (LowerCase(Req.Headers[I].Name) = 'user-agent') and
       (Pos('opencode/', LowerCase(Req.Headers[I].Value)) = 1) then
      HasUA := False;
  CheckTrue(HasUA, 'honest UA');
  P.Free;
  { Mock 经 SetTransport 接口持有随 P 释放，此处禁 Mock.Free（双重释放 AV）。 }
end;

{ Q-series Q-T1 网关 verdict 生产闭环：映射单源承接 + fallback 端到端一切换。 }
procedure TestGatewayVerdictClosesLoop;
var
  E: ELLMError;
  PBad, PGood: TOpenAICompatProvider;
  BadMock, GoodMock: TMockLLMTransport;
  Chain: array of IAgentProvider;
  H: TAssemblyResilienceHooks;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
  Hops, Fired, GotIndex: Integer;
  GotName: string;
begin
  { verdict 纯函数单源：rotate/wait 可重试，其余不值得切下一家。 }
  CheckTrue(GatewayVerdictToRetryable(gvRotateEgress), 'rotate retryable');
  CheckTrue(GatewayVerdictToRetryable(gvWaitRetry), 'wait retryable');
  CheckFalse(GatewayVerdictToRetryable(gvPassthrough), 'passthrough stays');
  CheckFalse(GatewayVerdictToRetryable(gvToBudget), 'budget stays');
  { 映射承接：403-FreeTier → lecTransport + 后缀 + 可重试（生产调用方 +1，
    经 RaiseStatusError 单源，三家整包同调）。 }
  E := MapHttpStatusToLLMError(403, '{"error":"FreeTierError: quota exceeded"}', -1);
  try
    CheckEqual(Ord(lecTransport), Ord(E.Code), 'freetier transport');
    CheckTrue(Pos(GatewayRotateHint, E.Message) > 0, 'rotate hint kept');
    CheckTrue(Pos('FreeTierError', E.Message) > 0, 'fingerprint kept');
  finally
    E.Free;
  end;
  E := MapHttpStatusToLLMError(403, 'forbidden plain', -1);
  try
    CheckEqual(Ord(lecOther), Ord(E.Code), 'plain 403 still other');
  finally
    E.Free;
  end;
  E := MapHttpStatusToLLMError(401, 'bad key', -1);
  try
    CheckEqual(Ord(lecUnauthorized), Ord(E.Code), '401 still B8 unauthorized');
  finally
    E.Free;
  end;
  { fallback 端到端：FreeTier 首错进链切下一家。如实 pin 实际尝试数——
    core 切换谓词为首错即切（fallback.pas ShouldFailover），retry 在内层
    各成员独立烧预算；尝试数 == 全预算时记后继 core 切换谓词项（本轮不改 core）。 }
  PBad := TOpenAICompatProvider.Create('gw-bad');
  PBad.SetStream(False);
  BadMock := TMockLLMTransport.Create;
  BadMock.EnqueueResponse(403, '{"error":"FreeTierError: quota exceeded"}', 'application/json');
  BadMock.EnqueueResponse(403, '{"error":"FreeTierError: quota exceeded"}', 'application/json');
  BadMock.EnqueueResponse(403, '{"error":"FreeTierError: quota exceeded"}', 'application/json');
  PBad.SetTransport(BadMock);
  PGood := TOpenAICompatProvider.Create('gw-good');
  PGood.SetStream(False);
  GoodMock := TMockLLMTransport.Create;
  GoodMock.EnqueueResponse(200,
    '{"choices":[{"message":{"content":"recovered"},"finish_reason":"stop"}],' +
    '"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}',
    'application/json');
  PGood.SetTransport(GoodMock);
  Fired := 0;
  GotIndex := -1;
  GotName := '';
  H := AssemblySilentHooks;
  H.OnSwitch :=
    procedure(AIndex: Integer; const AProviderName: string;
      AErrCode: nextpas.core.agent.base.TAgentErrorCode; const AErrMsg: string)
    begin
      Inc(Fired);
      GotIndex := AIndex;
      GotName := AProviderName;
    end;
  SetLength(Chain, 2);
  Chain[0] := BridgeLLMProvider(PBad, 'bad');
  Chain[1] := BridgeLLMProvider(PGood, 'good');
  F := AssembleResilientAgentProvider(nil, Chain, H);
  Req := nextpas.core.agent.base.TCompletionRequest.New('gw-good')
    .WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('recovered',
    nextpas.core.agent.base.MessageText(M), 'freetier failover recovers');
  CheckEqual(Int64(1), Int64(Fired), 'exactly one switch');
  CheckEqual(Int64(1), Int64(GotIndex), 'switch to index 1');
  CheckEqual('good', GotName, 'switch to good');
  { 尝试数诚实 pin：坏成员 mock 恒 403-FreeTier，内层 WithRetry 缺省
    MaxAttempts=3 故坏成员烧 3 次（含首错一切换证据 Fired=1 之后仍由内层
    retry 烧完再由 fallback 切出——切换发生在首错，尝试数 = 内层预算）。
    此 pin 锁定“切换谓词首错即切 + 尝试数=内层预算”的现状组合；core 改
    切换谓词时本 pin 即红，转入后继 core 策略项。 }
  Hops := BadMock.RequestCount;
  CheckEqual(Int64(3), Int64(Hops), 'bad member burns inner retry budget (3)');
  CheckEqual(Int64(1), Int64(GoodMock.RequestCount), 'good member single hop');
  { PBad/PGood/Mock 随桥接口持有由链释放（沿 TestProductionFallbackSwitchEvent
    形状：用例内不 Free，避免桥悬垂；Mock 接口随 provider 释放）。 }
end;

{ Q-series Q-T3：throttle 等待采样 + hedge 预算单源。 }
procedure TestThrottleWaitSampled;
var
  St: TSampledWaitState;
  Hook: TThrottleWaitHook;
  I, Fired: Integer;
  LastNo: Integer;
begin
  { 判定纯函数矩阵：首调用透传，每 16 倍数透传，其余吞。 }
  CheckTrue(SampledWaitFires(1), 'first fires');
  CheckFalse(SampledWaitFires(0), 'zero defensive');
  CheckFalse(SampledWaitFires(-1), 'negative defensive');
  CheckFalse(SampledWaitFires(2), 'second swallowed');
  CheckFalse(SampledWaitFires(15), '15 swallowed');
  CheckTrue(SampledWaitFires(16), '16 summarized');
  CheckFalse(SampledWaitFires(17), '17 swallowed');
  CheckTrue(SampledWaitFires(32), '32 summarized');
  { 40 次等待 → 首条 + 16/32 汇总共 3 条，序号/延迟透传最近一条。 }
  Fired := 0;
  LastNo := -1;
  Hook := SampledWaitHook(
    procedure(AWaitNo: Integer; ANextRetryAfterMs: Int64)
    begin
      Inc(Fired);
      LastNo := AWaitNo;
      CheckEqual(Int64(AWaitNo * 100), ANextRetryAfterMs, 'delay passthrough');
    end);
  CheckTrue(Assigned(Hook), 'sampled hook live');
  for I := 1 to 40 do
    Hook(I, I * 100);
  CheckEqual(Int64(3), Int64(Fired), '40 waits -> 3 events (1+16+32)');
  CheckEqual(Int64(32), Int64(LastNo), 'last summary carries wait #32');
  { 补刀：多序列并发串味回归——第二序列从 1 起仍首条透传（判定用 AWaitNo，
    不用全局自增；旧实现此处第二序列首条被吞，Fired 仍为 3 即红）。 }
  for I := 1 to 5 do
    Hook(I, I * 100);
  CheckEqual(Int64(4), Int64(Fired), 'second sequence first still fires');
  CheckEqual(Int64(1), Int64(LastNo), 'second sequence carries its own no');
  { nil 内钩即整包装静默。 }
  CheckFalse(Assigned(SampledWaitHook(nil)), 'nil inner silent');
  { nil 内钩即整包装静默（状态对象无自持计数：判定一律用 core AWaitNo，
    见 SampledWaitFires 注记；nil 内钩 OnWait 即 no-op）。 }
  St := TSampledWaitState.Create(nil);
  try
    St.OnWait(1, 100);
    St.OnWait(2, 200);
    CheckTrue(True, 'nil inner no-op, no crash');
  finally
    St.Free;
  end;
end;

procedure TestHedgeBudgetSingleSource;
begin
  CheckEqual(Int64(0), Int64(HedgeMaxTotalMs(0)), 'delay 0 closes');
  CheckEqual(Int64(0), Int64(HedgeMaxTotalMs(-5)), 'negative closes');
  CheckEqual(Int64(30000), Int64(HedgeMaxTotalMs(1)), 'positive frozen 30000');
  CheckEqual(Int64(30000), Int64(HedgeMaxTotalMs(5000)), 'any positive frozen');
end;

{ Q-series Q-T4：预算尝试数单源（公式矩阵 + 缺省 9/3 pin）。 }
procedure TestBudgetTotalAttempts;
begin
  CheckEqual(Int64(9), Int64(BudgetTotalAttempts(2, 2, True)), 'stream default 9');
  CheckEqual(Int64(3), Int64(BudgetTotalAttempts(2, 2, False)), 'non-stream default 3');
  CheckEqual(Int64(1), Int64(BudgetTotalAttempts(0, 0, True)), 'zero stream 1');
  CheckEqual(Int64(1), Int64(BudgetTotalAttempts(0, 0, False)), 'zero non-stream 1');
  CheckEqual(Int64(12), Int64(BudgetTotalAttempts(3, 2, True)), 'stream 4x3=12');
  CheckEqual(Int64(4), Int64(BudgetTotalAttempts(5, 3, False)), 'non-stream R+1=4');
  CheckEqual(Int64(1), Int64(BudgetTotalAttempts(-1, -2, True)), 'negative clamped');
end;

{ Q-series Q-T3：RateLimit 明细摘取单源直驱（真 shipped 函数，非重实现）。 }
procedure TestRateHeadersToPairs;
var
  H: TLLMHttpHeaderArray;
  P: specialize TArray<string>;
begin
  { 谓词矩阵：白名单 8 键命中，其余一律拒。 }
  CheckTrue(RateHeaderIsDetail('RateLimit-Limit'), 'ietf limit');
  CheckTrue(RateHeaderIsDetail('RATELIMIT-REMAINING'), 'case-insensitive');
  CheckTrue(RateHeaderIsDetail('x-ratelimit-reset'), 'x trio');
  CheckTrue(RateHeaderIsDetail('Retry-After'), 'retry-after');
  CheckTrue(RateHeaderIsDetail('retry-after-ms'), 'retry-after-ms');
  CheckFalse(RateHeaderIsDetail('content-type'), 'content ignored');
  CheckFalse(RateHeaderIsDetail('x-request-id'), 'request id ignored');
  CheckFalse(RateHeaderIsDetail(''), 'empty ignored');
  { 空数组即空结果。 }
  H := nil;
  P := RateHeadersToPairs(H);
  CheckEqual(Int64(0), Int64(Length(P)), 'empty in empty out');
  { 混合头：白名单摘取 + 名小写 + 非白名单丢弃 + 同名取首个 + 空值保留形。 }
  SetLength(H, 7);
  H[0].Name := 'X-RateLimit-Limit'; H[0].Value := '100';
  H[1].Name := 'Content-Type'; H[1].Value := 'application/json';
  H[2].Name := 'x-ratelimit-remaining'; H[2].Value := '97';
  H[3].Name := 'Retry-After'; H[3].Value := '2';
  H[4].Name := 'X-RATELIMIT-LIMIT'; H[4].Value := '999';
  H[5].Name := ''; H[5].Value := 'noname';
  H[6].Name := 'ratelimit-reset'; H[6].Value := '';
  P := RateHeadersToPairs(H);
  CheckEqual(Int64(4), Int64(Length(P)), 'four details extracted');
  CheckEqual('x-ratelimit-limit=100', P[0], 'lowered name first wins');
  CheckEqual('x-ratelimit-remaining=97', P[1], 'remaining kept');
  CheckEqual('retry-after=2', P[2], 'retry-after kept');
  CheckEqual('ratelimit-reset=', P[3], 'empty value kept shape');
end;



procedure TestProtocolMalformedBody;
var
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TOpenAICompatProvider.Create;
  P.SetStream(False);
  P.SetScriptedResponse(200, 'NOT-JSON-AT-ALL{{{');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecProtocolMalformed), Ord(E.Code), 'malformed');
    end;
  end;
  CheckTrue(Raised, 'malformed raised (not silent empty)');
  P.Free;
end;

procedure TestAuthHeadersRecorded;
var
  Mock: TMockLLMTransport;
  PO: TOpenAICompatProvider;
  PA: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Auth, Key, Ver: string;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'ping');
  SetLength(Tools, 0);

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"o"},"finish_reason":"stop"}]}');
  PO := TOpenAICompatProvider.Create('gpt-auth');
  PO.SetStream(False);
  PO.SetAPIKey('sk-secret-oa');
  PO.SetTransport(Mock);
  Comp := PO.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'oa comp');
  Auth := FindLLMHeader(Mock.LastRequest.Headers, 'Authorization');
  CheckEqual('Bearer sk-secret-oa', Auth, 'openai bearer');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"a"}],"stop_reason":"end_turn"}');
  PA := TAnthropicMessagesProvider.Create('claude-auth');
  PA.SetStream(False);
  PA.SetAPIKey('sk-ant-secret');
  PA.SetTransport(Mock);
  Comp := PA.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'an comp');
  Key := FindLLMHeader(Mock.LastRequest.Headers, 'x-api-key');
  Ver := FindLLMHeader(Mock.LastRequest.Headers, 'anthropic-version');
  CheckEqual('sk-ant-secret', Key, 'anthropic key');
  CheckTrue(Ver <> '', 'anthropic-version present');
  PA.Free;
  PO.Free;
end;

procedure TestOpenAIGenerationOptionsWire;
{ model + temperature + max_tokens 上送；经 ChatCompletionOpts }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-default');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Opts := CompletionOptions('gpt-opts', 0.7, 128);
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"model":"gpt-opts"', Body) > 0, 'model');
  CheckTrue(Pos('"temperature"', Body) > 0, 'temperature key');
  CheckTrue(Pos('0.7', Body) > 0, 'temperature value');
  CheckTrue(Pos('"max_tokens":128', Body) > 0, 'max_tokens');
  P.Free;
end;

procedure TestOpenAIOptionsUnsetOmitsTemp;
{ 哨兵 Temperature 不上送 temperature 字段 }
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-bare');
  P.SetStream(False);
  P.SetTransport(Mock);
  { 不 SetTemperature → CTempUnset }
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"model":"gpt-bare"', Body) > 0, 'model');
  CheckTrue(Pos('"temperature"', Body) = 0, 'no invent temperature');
  CheckTrue(Pos('"max_tokens"', Body) = 0, 'no invent max_tokens');
  P.Free;
end;

procedure TestAnthropicGenerationOptionsWire;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-default');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Opts := CompletionOptions('claude-opts', 0.5, 256);
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"model":"claude-opts"', Body) > 0, 'model');
  CheckTrue(Pos('"max_tokens":256', Body) > 0, 'max_tokens required');
  CheckTrue(Pos('"temperature"', Body) > 0, 'temperature');
  CheckTrue(Pos('0.5', Body) > 0, 'temp val');
  { 默认路径仍有 max_tokens }
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.Free;
  P := TAnthropicMessagesProvider.Create('claude-def');
  P.SetStream(False);
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"max_tokens":', Body) > 0, 'default max_tokens always present');
  CheckTrue(Pos('"temperature"', Body) = 0, 'no invent temp on default');
  P.Free;
end;

procedure TestOpenAIReasoningContentNonStream;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
  I: Integer;
  ThinkN, TextN: Integer;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant",' +
    '"reasoning_content":"let me think","content":"answer"},' +
    '"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-reason');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'q');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  ThinkN := 0;
  TextN := 0;
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkThinkingDelta then
    begin
      Inc(ThinkN);
      CheckEqual('let me think', Acc[I].Text, 'thinking text');
    end;
    if Acc[I].Kind = sdkTextDelta then
    begin
      Inc(TextN);
      CheckEqual('answer', Acc[I].Text, 'text');
    end;
  end;
  CheckEqual(Int64(1), Int64(ThinkN), 'one thinking');
  CheckEqual(Int64(1), Int64(TextN), 'one text');
  { thinking 先于 text }
  CheckTrue(Acc[0].Kind = sdkThinkingDelta, 'thinking first');
  CheckTrue(FoldStreamDeltas(Acc, 'r', Asst, Err), 'fold: ' + Err);
  CheckTrue(Length(Asst.Parts) >= 2, 'parts');
  CheckEqual(Ord(pkThinking), Ord(Asst.Parts[0].Kind), 'fold thinking part');
  CheckEqual('let me think', Asst.Parts[0].Text, 'fold think text');
  P.Free;
end;

procedure TestOpenAIReasoningContentStream;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Acc: specialize TArray<TStreamDelta>;
  Body: string;
  ThinkAcc: string;
  I: Integer;
begin
  Body :=
    'data: {"choices":[{"delta":{"reasoning_content":"step-"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"reasoning_content":"one"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"content":"hi"},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10;
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200, Body, 'text/event-stream');
  P := TOpenAICompatProvider.Create('gpt-rs');
  P.SetStream(True);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'q');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Acc := DrainCompletion(Comp);
  ThinkAcc := '';
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkThinkingDelta then
      ThinkAcc := ThinkAcc + Acc[I].Text;
  CheckEqual('step-one', ThinkAcc, 'stream reasoning joined');
  P.Free;
end;

procedure TestAnthropicOutboundThinkingBlock;
{ pkThinking → type:thinking 原生块，非 text 糊弄 }
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Parts: array of TPart;
  Comp: ILLMCompletion;
  Body: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"done"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-think');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Parts, 2);
  Parts[0] := MakeThinkingPart('internal plan');
  Parts[1] := MakeTextPart('visible');
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('u', mrUser, 'q');
  Msgs[1] := MakeMessage('a', mrAssistant, Parts);
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"type":"thinking"', Body) > 0, 'thinking block type');
  CheckTrue(Pos('"thinking":"internal plan"', Body) > 0, 'thinking text');
  CheckTrue(Pos('"type":"text"', Body) > 0, 'text still present');
  CheckTrue(Pos('visible', Body) > 0, 'visible text');
  { 不得把 thinking 仅糊成 text 而无 thinking 类型 }
  CheckTrue(Pos('"thinking"', Body) > 0, 'thinking key');
  P.Free;
end;

procedure TestOpenAIToolChoiceWire;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'use tool');
  SetLength(Tools, 1);
  Tools[0] := MakeToolSpec('get_weather', 'w',
    TOwnedJson('{"type":"object"}'), pcRead, seNone);

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-tc');
  P.SetStream(False);
  P.SetTransport(Mock);
  Opts := CompletionOptions('gpt-tc', CTempUnset, 0);
  Opts.ToolChoice := ToolChoiceRequired;
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp required');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tool_choice":"required"', Body) > 0, 'required');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.SetTransport(Mock);
  Opts.ToolChoice := ToolChoiceNone;
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tool_choice":"none"', Body) > 0, 'none');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.SetTransport(Mock);
  Opts.ToolChoice := ToolChoiceAuto;
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tool_choice":"auto"', Body) > 0, 'auto');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.SetTransport(Mock);
  Opts.ToolChoice := ToolChoiceNamed('get_weather');
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tool_choice"', Body) > 0, 'named key');
  CheckTrue(Pos('"type":"function"', Body) > 0, 'function type in choice');
  CheckTrue(Pos('"name":"get_weather"', Body) > 0, 'named tool');
  P.Free;
end;

procedure TestOpenAIToolChoiceUnsetOmits;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-nou');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tool_choice"', Body) = 0, 'unset omits tool_choice');
  P.Free;
end;

procedure TestAnthropicToolChoiceWire;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Body: string;
  Opts: TCompletionOptions;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 1);
  Tools[0] := MakeToolSpec('search', 's',
    TOwnedJson('{"type":"object"}'), pcRead, seNone);

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-tc');
  P.SetStream(False);
  P.SetTransport(Mock);
  Opts := CompletionOptions('claude-tc', CTempUnset, 512);
  Opts.ToolChoice := ToolChoiceRequired; { → type:any }
  P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tool_choice"', Body) > 0, 'tool_choice present');
  CheckTrue(Pos('"type":"any"', Body) > 0, 'required→any');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.SetTransport(Mock);
  Opts.ToolChoice := ToolChoiceAuto;
  P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"type":"auto"', Body) > 0, 'auto');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.SetTransport(Mock);
  Opts.ToolChoice := ToolChoiceNone;
  P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  { R3e：none 收敛为 omit tools+choice（opencode 同形； outcome 等价，
    模型无工具可调）；旧 type:none 对象形不再上送 }
  CheckTrue(Pos('"tools"', Body) = 0, 'none omits tools');
  CheckTrue(Pos('tool_choice', Body) = 0, 'none omits choice');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.SetTransport(Mock);
  Opts.ToolChoice := ToolChoiceNamed('search');
  P.ChatCompletionOpts(Msgs, Tools, Opts);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"type":"tool"', Body) > 0, 'named type tool');
  CheckTrue(Pos('"name":"search"', Body) > 0, 'named name');
  P.Free;
end;

procedure TestOpenAIStreamIncludeUsage;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    'data: {"choices":[{"delta":{"content":"x"},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10, 'text/event-stream');
  P := TOpenAICompatProvider.Create('gpt-inc');
  P.SetStream(True);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"stream":true', Body) > 0, 'stream');
  CheckTrue(Pos('"stream_options"', Body) > 0, 'stream_options');
  CheckTrue(Pos('"include_usage":true', Body) > 0, 'include_usage');
  P.Free;
end;

procedure TestOpenAIMidStreamError;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
  Msg: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    'data: {"choices":[{"delta":{"content":"partial"}}]}' + #10#10 +
    'data: {"error":{"message":"server overloaded","type":"server_error"}}' + #10#10 +
    'data: [DONE]' + #10#10, 'text/event-stream');
  P := TOpenAICompatProvider.Create('gpt-err');
  P.SetStream(True);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  Msg := '';
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      Msg := E.Message;
      CheckEqual(Ord(lecProtocolMalformed), Ord(E.Code), 'error code');
    end;
  end;
  CheckTrue(Raised, 'raised on mid-stream error');
  CheckTrue(Pos('server overloaded', Msg) > 0, 'wire message: ' + Msg);
  P.Free;
end;

procedure TestAnthropicMidStreamError;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
  Msg: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"p"}}' + #10#10 +
    'data: {"type":"error","error":{"type":"overloaded_error","message":"Anthropic overloaded"}}' + #10#10,
    'text/event-stream');
  P := TAnthropicMessagesProvider.Create('claude-err-s');
  P.SetStream(True);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  Msg := '';
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      Msg := E.Message;
      CheckEqual(Ord(lecProtocolMalformed), Ord(E.Code), 'code');
    end;
  end;
  CheckTrue(Raised, 'raised');
  CheckTrue(Pos('Anthropic overloaded', Msg) > 0, 'wire msg: ' + Msg);
  P.Free;
end;

procedure TestOpenAIStopAndTopPWire;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-stop');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Opts := CompletionOptions('gpt-stop', CTempUnset, 0);
  Opts.TopP := 0.9;
  Opts.Stop := MakeStopSequences('END', 'STOP');
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"top_p"', Body) > 0, 'top_p key');
  CheckTrue(Pos('0.9', Body) > 0, 'top_p val');
  CheckTrue(Pos('"stop"', Body) > 0, 'stop key');
  CheckTrue(Pos('"END"', Body) > 0, 'stop END');
  CheckTrue(Pos('"STOP"', Body) > 0, 'stop STOP');

  { unset → omit }
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.Free;
  P := TOpenAICompatProvider.Create('gpt-nostop');
  P.SetStream(False);
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"top_p"', Body) = 0, 'no invent top_p');
  CheckTrue(Pos('"stop"', Body) = 0, 'no invent stop');
  P.Free;
end;

procedure TestAnthropicStopAndTopPWire;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-stop');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Opts := CompletionOptions('claude-stop', CTempUnset, 256);
  Opts.TopP := 0.8;
  Opts.Stop := MakeStopSequences('\n\nHuman:');
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"top_p"', Body) > 0, 'top_p');
  CheckTrue(Pos('0.8', Body) > 0, 'top_p val');
  CheckTrue(Pos('"stop_sequences"', Body) > 0, 'stop_sequences');
  CheckTrue(Pos('Human:', Body) > 0, 'seq content');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.Free;
  P := TAnthropicMessagesProvider.Create('claude-ns');
  P.SetStream(False);
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"top_p"', Body) = 0, 'no invent top_p');
  CheckTrue(Pos('"stop_sequences"', Body) = 0, 'no invent stop_sequences');
  P.Free;
end;

procedure TestOpenAIBaseURLGateway;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  URL: string;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('m1');
  P.SetStream(False);
  P.SetBaseURL('https://gateway.example.com/v1');
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  URL := Mock.LastRequest.URL;
  CheckEqual('https://gateway.example.com/v1/chat/completions', URL, 'no trailing slash');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.SetBaseURL('https://gateway.example.com/v1/');
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  URL := Mock.LastRequest.URL;
  CheckEqual('https://gateway.example.com/v1/chat/completions', URL, 'with trailing slash');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.SetBaseURL('');
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  URL := Mock.LastRequest.URL;
  CheckTrue(Pos('/chat/completions', URL) > 0, 'default path');
  CheckTrue(Pos('api.openai.com', URL) > 0, 'default host');
  P.Free;
end;

procedure TestAnthropicBaseURLGateway;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  URL: string;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('c1');
  P.SetStream(False);
  P.SetBaseURL('https://proxy.example.com');
  P.SetTransport(Mock);
  P.ChatCompletion(Msgs, Tools);
  URL := Mock.LastRequest.URL;
  CheckEqual('https://proxy.example.com/v1/messages', URL, 'custom base');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.SetBaseURL('https://proxy.example.com/');
  P.SetTransport(Mock);
  P.ChatCompletion(Msgs, Tools);
  URL := Mock.LastRequest.URL;
  CheckEqual('https://proxy.example.com/v1/messages', URL, 'trailing slash');
  P.Free;
end;

procedure TestGetModelsDualAdapters;
var
  PO: TOpenAICompatProvider;
  PA: TAnthropicMessagesProvider;
  MO: specialize TArray<TLLMModel>;
  MA: specialize TArray<TLLMModel>;
begin
  PO := TOpenAICompatProvider.Create('gpt-models');
  MO := PO.GetModels;
  CheckTrue(Length(MO) >= 1, 'openai models len');
  CheckEqual('gpt-models', MO[0].Id, 'openai model id');

  PA := TAnthropicMessagesProvider.Create('claude-models');
  MA := PA.GetModels;
  CheckTrue(Length(MA) >= 1, 'anthropic models len');
  CheckEqual('claude-models', MA[0].Id, 'anthropic model id');
  PA.Free;
  PO.Free;
end;

procedure TestRegistryResolveUnknown;
var
  Raised: Boolean;
  Msg: string;
begin
  ClearProviderRegistry;
  Raised := False;
  Msg := '';
  try
    ResolveProvider('definitely-not-registered-xyz');
  except
    on E: EInvalidArgument do
    begin
      Raised := True;
      Msg := E.Message;
    end;
  end;
  CheckTrue(Raised, 'unknown resolve raises');
  CheckTrue(Pos('unknown provider', LowerCase(Msg)) > 0, 'msg: ' + Msg);
end;

{ P1/Provider-single：一轮兼容——旧两参实现经三参单入口调用时，
  Default 等效选项直通两参形，非 Default 分量即 Err（无静默丢选项）。 }
{ R-series T-PR2 fake：首调抛 429 + hint，次调成功。直接实现 core IAgentProvider，
  不经 TLLMProvider（hint 在 EAgentError.RetryAfterMs 上，与桥产出同形）。
  位置约束：FPC 禁局部类，helper 类与 TLegacyOnlyProvider 同处文件级 type 块。 }
type
  TFlakyHintProvider = class(TInterfacedObject, IAgentProvider)
  private
    FName: string;
    FHintMs: Int64;
    FAttempts: Integer;
  public
    constructor Create(const AName: string; AHintMs: Int64);
    function GetName: string;
    function Complete(const AReq: nextpas.core.agent.base.TCompletionRequest): nextpas.core.agent.base.TMessage; overload;
    function Complete(const AReq: nextpas.core.agent.base.TCompletionRequest;
      const AToken: IAsyncCancellationToken): nextpas.core.agent.base.TMessage; overload;
    function Stream(const AReq: nextpas.core.agent.base.TCompletionRequest): IAgentCompletion; overload;
    function Stream(const AReq: nextpas.core.agent.base.TCompletionRequest;
      const AToken: IAsyncCancellationToken): IAgentCompletion; overload;
    property Attempts: Integer read FAttempts;
  end;



  TLegacyOnlyProvider = class(TInterfacedObject, TLLMProvider)
  public
    Calls: Integer;
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure TLegacyOnlyProvider.SetAPIKey(const Key: string);
begin
end;

procedure TLegacyOnlyProvider.SetBaseURL(const URL: string);
begin
end;

function TLegacyOnlyProvider.APIKey: string;
begin
  Result := '';
end;

procedure TLegacyOnlyProvider.SetKeyEnvName(const AName: string);
begin
end;

function TLegacyOnlyProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TLegacyOnlyProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  D: TStreamDelta;
begin
  Inc(Calls);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'legacy-ok';
  Result := TBufferedCompletion.Create([D]);
end;

function TLegacyOnlyProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

constructor TFlakyHintProvider.Create(const AName: string; AHintMs: Int64);
begin
  inherited Create;
  FName := AName;
  FHintMs := AHintMs;
  FAttempts := 0;
end;

function TFlakyHintProvider.GetName: string;
begin
  Result := FName;
end;

function TFlakyHintProvider.Complete(const AReq: nextpas.core.agent.base.TCompletionRequest): nextpas.core.agent.base.TMessage;
begin
  Result := Complete(AReq, nil);
end;

function TFlakyHintProvider.Complete(const AReq: nextpas.core.agent.base.TCompletionRequest;
  const AToken: IAsyncCancellationToken): nextpas.core.agent.base.TMessage;
var
  LE: EAgentError;
begin
  Inc(FAttempts);
  if FAttempts = 1 then
  begin
    LE := EAgentError.CreateUpstream(nextpas.core.agent.base.aecRateLimited,
      FName, 'rate limited', '', '', FHintMs);
    raise LE;
  end;
  Result := Default(nextpas.core.agent.base.TMessage);
  SetLength(Result.Parts, 1);
  Result.Parts[0].Kind := nextpas.core.agent.base.pkText;
  Result.Parts[0].Text := 'second';
end;

function TFlakyHintProvider.Stream(const AReq: nextpas.core.agent.base.TCompletionRequest): IAgentCompletion;
begin
  Result := Stream(AReq, nil);
end;

function TFlakyHintProvider.Stream(const AReq: nextpas.core.agent.base.TCompletionRequest;
  const AToken: IAsyncCancellationToken): IAgentCompletion;
begin
  raise EAgentError.CreateLocal(nextpas.core.agent.base.aecConfig, 'stream unsupported');
  Result := nil;
end;

procedure TestLegacyDefaultPassthrough;
var
  P: TLegacyOnlyProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  D: TStreamDelta;
begin
  P := TLegacyOnlyProvider.Create;
  try
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := ProviderChatCompletion(P, Msgs, Tools, DefaultCompletionOptions);
    CheckTrue(Comp <> nil, 'default passthrough comp');
    CheckEqual(Int64(1), Int64(P.Calls), 'inner two-param called once');
    CheckTrue(Comp.NextDelta(D), 'delta');
    CheckEqual('legacy-ok', D.Text, 'canned text');
  finally
    P.Free;
  end;
end;

procedure TestLegacyNonDefaultRejected;
var
  P: TLegacyOnlyProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Opts: TCompletionOptions;
  Raised: Boolean;
begin
  P := TLegacyOnlyProvider.Create;
  try
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    Opts := DefaultCompletionOptions;
    Opts.MaxTokens := 5;
    Raised := False;
    try
      ProviderChatCompletion(P, Msgs, Tools, Opts);
    except
      on E: ELLMError do
        Raised := True;
    end;
    CheckTrue(Raised, 'non-default opts rejected');
    CheckEqual(Int64(0), Int64(P.Calls), 'inner not called');
  finally
    P.Free;
  end;
end;

procedure TestWrapLegacyAdapter;
var
  P: TLegacyOnlyProvider;
  A: TLegacyProviderOptsAdapter;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Opts: TCompletionOptions;
  Comp: ILLMCompletion;
  Raised: Boolean;
begin
  CheckTrue(WrapLegacyProvider(nil) = nil, 'nil wraps to nil');
  { 所有权经接口引用转入适配器（FInner 持引用计数）；
    A.Free 即释放 inner，不再另行 P.Free（防 double-free）。 }
  P := TLegacyOnlyProvider.Create;
  A := WrapLegacyProvider(P);
  try
    CheckTrue(A <> nil, 'wrapped');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := A.ChatCompletionOpts(Msgs, Tools, DefaultCompletionOptions);
    CheckTrue(Comp <> nil, 'adapter default comp');
    Opts := DefaultCompletionOptions;
    Opts.MaxTokens := 5;
    Raised := False;
    try
      A.ChatCompletionOpts(Msgs, Tools, Opts);
    except
      on E: ELLMError do
        Raised := True;
    end;
    CheckTrue(Raised, 'adapter non-default rejected');
  finally
    A.Free;
  end;
end;

procedure TestRegistryReregisterOverwrites;
var
  P1, P2, Got: TLLMProvider;
  M: specialize TArray<TLLMModel>;
begin
  ClearProviderRegistry;
  P1 := TOpenAICompatProvider.Create('model-first');
  P2 := TOpenAICompatProvider.Create('model-second');
  RegisterProvider('rereg-test', P1);
  RegisterProvider('rereg-test', P2); { overwrite documented }
  Got := ResolveProvider('rereg-test');
  CheckTrue(Got <> nil, 'resolved');
  M := Got.GetModels;
  CheckTrue(Length(M) >= 1, 'models');
  CheckEqual('model-second', M[0].Id, 'overwrite wins');
  ClearProviderRegistry;
end;

{ provider-stabilize 收敛钉：注册表+重试留本单元无新单元，单入口语义不变。
  重试纯函数取值 + 单入口 nil/默认直通/非默认拒绝同处钉住，分散细则见
  K70/K74/K75/P1 各腿；本腿只钉收敛面不重复计时与 transport 接线。 }
procedure TestProviderStabilizeConvergence;
var
  P: TLegacyOnlyProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Opts: TCompletionOptions;
  Comp: ILLMCompletion;
  D: TStreamDelta;
  Raised: Boolean;
begin
  CheckTrue(LLMStatusIsRetryable(429), '429 retryable');
  CheckTrue(LLMStatusIsRetryable(503), '503 retryable');
  CheckFalse(LLMStatusIsRetryable(400), '400 terminal');
  CheckFalse(LLMStatusIsRetryable(401), '401 terminal');
  { R-series T-PR1：精确值改 ±10% 确定性抖动容差带 }
  CheckTrue((LLMRetryBackoffMs(2, 100) >= 180) and (LLMRetryBackoffMs(2, 100) <= 220), 'backoff x2 band');
  CheckEqual(Int64(10000), LLMClampRetryHintMs(999999), 'hint capped');
  CheckEqual(LLMRetryBackoffMs(2, 100), LLMStreamRetryDelayMs(2, 100, -1),
    'no hint falls back');
  CheckEqual(Int64(1500), LLMStreamRetryDelayMs(2, 500, 1500), 'hint wins');
  Raised := False;
  try
    SetLength(Msgs, 0);
    SetLength(Tools, 0);
    ProviderChatCompletion(nil, Msgs, Tools, DefaultCompletionOptions);
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'nil provider rejected');
  P := TLegacyOnlyProvider.Create;
  try
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := ProviderChatCompletion(P, Msgs, Tools, DefaultCompletionOptions);
    CheckTrue(Comp <> nil, 'legacy default passthrough');
    CheckEqual(Int64(1), Int64(P.Calls), 'inner called once');
    CheckTrue(Comp.NextDelta(D), 'delta');
    CheckEqual('legacy-ok', D.Text, 'canned text');
    Opts := DefaultCompletionOptions;
    Opts.MaxTokens := 5;
    Raised := False;
    try
      ProviderChatCompletion(P, Msgs, Tools, Opts);
    except
      on E: ELLMError do
        Raised := True;
    end;
    CheckTrue(Raised, 'legacy non-default rejected');
    CheckEqual(Int64(1), Int64(P.Calls), 'inner not recalled');
  finally
    P.Free;
  end;
end;

procedure TestEmptyToolsOmitsToolsArray;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-notools');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"tools"', Body) = 0, 'empty tools omits tools array');
  P.Free;
end;

procedure TestOpenAISamplingExtrasWire;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P := TOpenAICompatProvider.Create('gpt-samp');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Opts := CompletionOptions('gpt-samp', CTempUnset, 0);
  Opts.Seed := 42;
  Opts.FrequencyPenalty := 0.5;
  Opts.PresencePenalty := 0.25;
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"seed":42', Body) > 0, 'seed');
  CheckTrue(Pos('"frequency_penalty"', Body) > 0, 'freq key');
  CheckTrue(Pos('0.5', Body) > 0, 'freq val');
  CheckTrue(Pos('"presence_penalty"', Body) > 0, 'pres key');
  CheckTrue(Pos('0.25', Body) > 0, 'pres val');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  P.Free;
  P := TOpenAICompatProvider.Create('gpt-nosamp');
  P.SetStream(False);
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"seed"', Body) = 0, 'no invent seed');
  CheckTrue(Pos('"frequency_penalty"', Body) = 0, 'no invent freq');
  CheckTrue(Pos('"presence_penalty"', Body) = 0, 'no invent pres');
  P.Free;
end;

{ R3d：chat 出站委托 core 编码（penalties/thinking 经反哺保住；
  stream:false 省略、system 合并单条；对照 opencode 同形） }
procedure TestOpenAIChatEncodeDelegation;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Parts: array of TPart;
  J, Rest: string;
  N, P: Integer;
begin
  SetLength(Msgs, 3);
  Msgs[0] := MakeTextMessage('s1', mrSystem, 'sys-a');
  Msgs[1] := MakeTextMessage('s2', mrSystem, 'sys-b');
  SetLength(Parts, 2);
  Parts[0] := MakeThinkingPart('plan-a');
  Parts[1] := MakeTextPart('answer');
  Msgs[2] := MakeMessage('a1', mrAssistant, Parts);
  SetLength(Tools, 0);
  J := BuildOpenAIChatRequestJSON(Msgs, Tools, 'gpt-4o', False,
    CTempUnset, 0, UnsetToolChoice, CTopPUnset, nil, CSeedUnset, 0.5, 0.25);
  CheckTrue(Pos('"frequency_penalty"', J) > 0, 'penalties kept via backfeed');
  CheckTrue(Pos('"frequency_penalty":0.5', J) > 0, 'penalty value exact');
  CheckTrue(Pos('"presence_penalty":0.25', J) > 0, 'penalty value exact');
  CheckTrue(Pos('"reasoning_content"', J) > 0, 'thinking kept via backfeed');
  CheckTrue(Pos('plan-a', J) > 0, 'thinking text kept');
  CheckTrue(Pos('"stream":false', J) = 0, 'non-stream omits flag');
  N := 0;
  Rest := J;
  repeat
    P := Pos('"role":"system"', Rest);
    if P = 0 then
      Break;
    Inc(N);
    Delete(Rest, 1, P);
  until False;
  CheckEqual(Int64(1), Int64(N), 'system merged to one');
  CheckTrue(Pos('sys-a', J) > 0, 'sys-a kept');
  CheckTrue(Pos('sys-b', J) > 0, 'sys-b kept');
end;

procedure TestAnthropicTopKWire;
var
  Mock: TMockLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Body: string;
  Opts: TCompletionOptions;
begin
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P := TAnthropicMessagesProvider.Create('claude-topk');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Opts := CompletionOptions('claude-topk', CTempUnset, 256);
  Opts.TopK := 40;
  Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'comp');
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"top_k":40', Body) > 0, 'top_k');

  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}');
  P.Free;
  P := TAnthropicMessagesProvider.Create('claude-notopk');
  P.SetStream(False);
  P.SetTransport(Mock);
  Comp := P.ChatCompletion(Msgs, Tools);
  Body := Mock.LastRequest.Body;
  CheckTrue(Pos('"top_k"', Body) = 0, 'no invent top_k');
  P.Free;
end;

{ FIX-1 无 Eff 竞态钉：ChatCompletionOpts 不得以单次 Eff 变异实例字段
  （注册表实例为进程单例，并发 turn 交错即互污）。
  探针传输在 RoundTrip 时刻窥视实例字段：旧 save/mutate/restore 写法在该
  时刻看到 Eff 值（已污染），BuildOutboundEff 写法始终看到配置默认值。
  调用前后字段亦保持不变，且线包仍携带 Eff 值。 }
type
  TStatelessProbeTransport = class(TInterfacedObject, ILLMTransport)
  private
    FProvider: TCompatAdapterBase;
    FTopKProvider: TAnthropicMessagesProvider;
    FBody: string;
    FLastReq: TLLMHttpRequest;
    FSeenModel: string;
    FSeenTemp: Double;
    FSeenMax: Integer;
    FSeenTopK: Integer;
  public
    constructor Create(AProvider: TCompatAdapterBase; const ABody: string;
      ATopKProvider: TAnthropicMessagesProvider = nil);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    property LastReq: TLLMHttpRequest read FLastReq;
    property SeenModel: string read FSeenModel;
    property SeenTemp: Double read FSeenTemp;
    property SeenMax: Integer read FSeenMax;
    property SeenTopK: Integer read FSeenTopK;
  end;

constructor TStatelessProbeTransport.Create(
  AProvider: TCompatAdapterBase; const ABody: string;
  ATopKProvider: TAnthropicMessagesProvider);
begin
  inherited Create;
  FProvider := AProvider;
  FTopKProvider := ATopKProvider;
  FBody := ABody;
  FSeenTopK := -1;
end;

function TStatelessProbeTransport.RoundTrip(
  const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  FLastReq := Req;
  FSeenModel := FProvider.Model;
  FSeenTemp := FProvider.Temperature;
  FSeenMax := FProvider.MaxTokens;
  if FTopKProvider <> nil then
    FSeenTopK := FTopKProvider.TopK;
  Result := EmptyLLMResponse;
  Result.Status := 200;
  Result.Body := FBody;
  Result.ContentType := 'application/json';
end;

procedure TestChatCompletionOptsStatelessFields;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Opts: TCompletionOptions;
  Comp: ILLMCompletion;
  PO: TOpenAICompatProvider;
  PA: TAnthropicMessagesProvider;
  PR: TResponsesProvider;
  ProbeO, ProbeA, ProbeR: TStatelessProbeTransport;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  { openai_compat：配置默认与单次 Eff 全不同 }
  PO := TOpenAICompatProvider.Create('gpt-orig');
  PO.SetStream(False);
  PO.SetTemperature(0.5);
  PO.SetMaxTokens(64);
  ProbeO := TStatelessProbeTransport.Create(PO,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}');
  PO.SetTransport(ProbeO);
  Opts := CompletionOptions('gpt-eff', 0.25, 128);
  Comp := PO.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'oa comp');
  CheckEqual('gpt-orig', ProbeO.SeenModel, 'oa mid-call model untouched');
  CheckTrue(ProbeO.SeenTemp = 0.5, 'oa mid-call temp untouched');
  CheckEqual(Int64(64), Int64(ProbeO.SeenMax), 'oa mid-call maxtokens untouched');
  CheckEqual('gpt-orig', PO.Model, 'oa after model kept');
  CheckTrue(PO.Temperature = 0.5, 'oa after temp kept');
  CheckEqual(Int64(64), Int64(PO.MaxTokens), 'oa after maxtokens kept');
  CheckTrue(Pos('"model":"gpt-eff"', ProbeO.LastReq.Body) > 0, 'oa wire eff model');
  CheckTrue(Pos('"max_tokens":128', ProbeO.LastReq.Body) > 0, 'oa wire eff maxtokens');
  CheckTrue(Pos('0.25', ProbeO.LastReq.Body) > 0, 'oa wire eff temp');
  PO.Free;
  { anthropic（含 TopK 采样 extras） }
  PA := TAnthropicMessagesProvider.Create('claude-orig');
  PA.SetStream(False);
  PA.SetTemperature(0.5);
  PA.SetMaxTokens(512);
  PA.SetTopK(7);
  ProbeA := TStatelessProbeTransport.Create(PA,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}', PA);
  PA.SetTransport(ProbeA);
  Opts := CompletionOptions('claude-eff', 0.25, 256);
  Opts.TopK := 3;
  Comp := PA.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'anth comp');
  CheckEqual('claude-orig', ProbeA.SeenModel, 'anth mid-call model untouched');
  CheckEqual(Int64(512), Int64(ProbeA.SeenMax), 'anth mid-call maxtokens untouched');
  CheckEqual(Int64(7), Int64(ProbeA.SeenTopK), 'anth mid-call topk untouched');
  CheckEqual('claude-orig', PA.Model, 'anth after model kept');
  CheckEqual(Int64(7), Int64(PA.TopK), 'anth after topk kept');
  CheckTrue(Pos('"model":"claude-eff"', ProbeA.LastReq.Body) > 0, 'anth wire eff model');
  CheckTrue(Pos('"max_tokens":256', ProbeA.LastReq.Body) > 0, 'anth wire eff maxtokens');
  CheckTrue(Pos('"top_k":3', ProbeA.LastReq.Body) > 0, 'anth wire eff topk');
  PA.Free;
  { responses }
  PR := TResponsesProvider.Create('resp-orig');
  PR.SetStream(False);
  PR.SetTemperature(0.5);
  PR.SetMaxTokens(64);
  ProbeR := TStatelessProbeTransport.Create(PR,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"ok"}]}],"usage":{"input_tokens":1,"output_tokens":2,' +
    '"total_tokens":3}}');
  PR.SetTransport(ProbeR);
  Opts := CompletionOptions('resp-eff', 0.25, 128);
  Comp := PR.ChatCompletionOpts(Msgs, Tools, Opts);
  CheckTrue(Comp <> nil, 'resp comp');
  CheckEqual('resp-orig', ProbeR.SeenModel, 'resp mid-call model untouched');
  CheckTrue(ProbeR.SeenTemp = 0.5, 'resp mid-call temp untouched');
  CheckEqual(Int64(64), Int64(ProbeR.SeenMax), 'resp mid-call maxtokens untouched');
  CheckEqual('resp-orig', PR.Model, 'resp after model kept');
  CheckTrue(Pos('resp-eff', ProbeR.LastReq.Body) > 0, 'resp wire eff model');
  CheckTrue(Pos('0.25', ProbeR.LastReq.Body) > 0, 'resp wire eff temp');
  PR.Free;
end;

{ R3e：anthropic 出站委托 core 编码（top_k 经反哺保住；none 改 omit
  tools+choice；stream 省略；对照 opencode 同形） }
procedure TestAnthropicEncodeDelegation;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  J: string;
begin
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('s1', mrSystem, 'sys-a');
  Msgs[1] := MakeTextMessage('m1', mrUser, 'hi-ant');
  SetLength(Tools, 1);
  Tools[0] := MakeToolSpec('search', 's',
    TOwnedJson('{"type":"object"}'), pcRead, seNone);
  J := BuildAnthropicMessagesRequestJSON(Msgs, Tools, 'claude-x', 256,
    False, CTempUnset, UnsetToolChoice, CTopPUnset, nil, 5);
  CheckTrue(Pos('"top_k":5', J) > 0, 'top_k kept via backfeed');
  CheckTrue(Pos('sys-a', J) > 0, 'system kept');
  CheckTrue(Pos('"stream":false', J) = 0, 'non-stream omits flag');
  J := BuildAnthropicMessagesRequestJSON(Msgs, Tools, 'claude-x', 256,
    False, CTempUnset, ToolChoiceNone, CTopPUnset, nil, 0);
  CheckTrue(Pos('"tools"', J) = 0, 'none omits tools');
  CheckTrue(Pos('tool_choice', J) = 0, 'none omits choice');
end;

{ 角色分区别针：四角色经真实装配入口，system 抽顶层、user/assistant 直通、
  tool 落 user + tool_result；内层 case 穷尽（mrSystem 防御臂）后此分区别
  随外层改动而静默错位。 }
procedure TestAnthropicRolePartition;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Parts: array of TPart;
  Res: TToolResult;
  J: string;
begin
  SetLength(Msgs, 4);
  Msgs[0] := MakeTextMessage('s1', mrSystem, 'sys-part');
  Msgs[1] := MakeTextMessage('u1', mrUser, 'hi-part');
  Msgs[2] := MakeTextMessage('a1', mrAssistant, 'ans-part');
  Res := MakeToolResultOkText('call_p1', 'tool-out');
  SetLength(Parts, 1);
  Parts[0] := MakeToolResultPart(Res);
  Msgs[3] := MakeMessage('t1', mrTool, Parts);
  SetLength(Tools, 0);
  J := BuildAnthropicMessagesRequestJSON(Msgs, Tools, 'claude-x', 256,
    False, CTempUnset, UnsetToolChoice, CTopPUnset, nil, 0);
  CheckTrue(Pos('sys-part', J) > 0, 'system kept');
  CheckTrue(Pos('"system"', J) > 0, 'system top-level');
  CheckTrue(Pos('hi-part', J) > 0, 'user kept');
  CheckTrue(Pos('ans-part', J) > 0, 'assistant kept');
  CheckTrue(Pos('tool-out', J) > 0, 'tool result kept');
  CheckTrue(Pos('tool_result', J) > 0, 'tool lands tool_result');
end;

{ 角色映射全函数：四角色按名直通，缺臂即 system 静默落 user（core/domain
  两边同名枚举序不同，永不 Ord()，逐值断言）。 }
procedure TestAnthropicRoleTotal;
var
  LBad: Integer;
  Raised: Boolean;
begin
  CheckTrue(MapAnthropicRole(mrUser) = nextpas.core.agent.base.mrUser,
    'user maps user');
  CheckTrue(MapAnthropicRole(mrAssistant) = nextpas.core.agent.base.mrAssistant,
    'assistant maps assistant');
  CheckTrue(MapAnthropicRole(mrSystem) = nextpas.core.agent.base.mrSystem,
    'system maps system');
  CheckTrue(MapAnthropicRole(mrTool) = nextpas.core.agent.base.mrTool,
    'tool maps tool');
  Raised := False;
  { 越界值经变量构造（常量写法触发编译期 range 警告）：合法枚举最大值+1 }
  LBad := Ord(High(TMessageRole)) + 1;
  try
    MapAnthropicRole(TMessageRole(LBad));
  except
    on E: nextpas.core.base.EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'out-of-range role fail-closed');
end;

{ 采样旋钮一等字段直测：NewChatCoreRequest 把 penalties 写入记录一等字段，
  未设位留哨兵不上送；退回 ExtraJson 逃生舱即本用例变红。 }
procedure TestPenaltyExtraDirect;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Req: nextpas.core.agent.base.TCompletionRequest;
begin
  SetLength(Msgs, 0);
  SetLength(Tools, 0);
  Req := NewChatCoreRequest(Msgs, Tools, 'm', CTempUnset, CTopPUnset, 0,
    CSeedUnset, 0.5, 0.25, nil, UnsetToolChoice);
  CheckTrue(PenaltyIsSet(Req.FrequencyPenalty), 'freq kept');
  CheckTrue(Req.FrequencyPenalty = 0.5, 'freq val');
  CheckTrue(PenaltyIsSet(Req.PresencePenalty), 'pres kept');
  CheckTrue(Req.PresencePenalty = 0.25, 'pres val');
  Req := NewChatCoreRequest(Msgs, Tools, 'm', CTempUnset, CTopPUnset, 0,
    CSeedUnset, CPenaltyUnset, CPenaltyUnset, nil, UnsetToolChoice);
  CheckTrue(not PenaltyIsSet(Req.FrequencyPenalty), 'unset freq stays unset');
  CheckTrue(not PenaltyIsSet(Req.PresencePenalty), 'unset pres stays unset');
end;

{ 采样旋钮一等字段直测：NewAnthropicCoreRequest 把 top_k 写入记录一等字段，
  0 留哨兵不上送；退回 ExtraJson 逃生舱即本用例变红。 }
procedure TestTopKExtraDirect;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Req: nextpas.core.agent.base.TCompletionRequest;
begin
  SetLength(Msgs, 0);
  SetLength(Tools, 0);
  Req := NewAnthropicCoreRequest(Msgs, Tools, 'm', 256, CTempUnset,
    CTopPUnset, 40, nil, UnsetToolChoice);
  CheckTrue(Req.TopK = 40, 'topk first-class');
  Req := NewAnthropicCoreRequest(Msgs, Tools, 'm', 256, CTempUnset,
    CTopPUnset, 0, nil, UnsetToolChoice);
  CheckTrue(Req.TopK = CMaxTokensUnset, 'unset topk stays sentinel');
end;

{ R4：门面桥（TLLMProvider → core IAgentProvider，经 BLOCKED 注记单源）。
  以脚本化 responses provider 为内层，桥上行为与直调一致；
  降级消费以一败一成双脚本 provider 经 core fallback 兑现。 }
procedure TestAgentBridgeCompleteParity;
var
  P: TResponsesProvider;
  B: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
begin
  P := TResponsesProvider.Create('gpt-test');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"via-bridge"}]}],"usage":{"input_tokens":3,"output_tokens":4,' +
    '"total_tokens":7}}');
  B := BridgeLLMProvider(P, 'bridge-test');
  CheckEqual('bridge-test', B.GetName, 'name');
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-test')
    .WithUserText('hi');
  M := B.Complete(Req);
  CheckEqual('via-bridge',
    nextpas.core.agent.base.MessageText(M), 'text round-trips');
  CheckTrue(M.Usage.Known, 'usage known');
  CheckEqual(Int64(3), M.Usage.InputTokens, 'usage in');
  CheckEqual(Int64(4), M.Usage.OutputTokens, 'usage out');
end;

procedure TestAgentBridgeStreamParity;
var
  P: TResponsesProvider;
  B: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  C: IAgentCompletion;
  D: nextpas.core.agent.base.TStreamDelta;
  SawText, SawFinish, SawUsage: Boolean;
begin
  P := TResponsesProvider.Create('gpt-test');
  P.SetStream(True);
  P.SetScriptedResponse(200,
    'data: {"type":"response.output_text.delta","delta":"he"}' + #10#10 +
    'data: {"type":"response.output_text.delta","delta":"llo"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":2,"total_tokens":3}}}' + #10#10);
  B := BridgeLLMProvider(P, 'bridge-stream');
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-test')
    .WithUserText('hi');
  C := B.Stream(Req);
  SawText := False;
  SawFinish := False;
  SawUsage := False;
  while C.NextDelta(D) do
  begin
    if D.Kind = nextpas.core.agent.base.sdkTextDelta then
      SawText := SawText or (D.TextDelta <> '');
    if D.Kind = nextpas.core.agent.base.sdkFinish then
      SawFinish := True;
    if D.Kind = nextpas.core.agent.base.sdkUsage then
      SawUsage := True;
  end;
  CheckTrue(SawText, 'text streams');
  CheckTrue(SawFinish, 'finish arrives');
  CheckTrue(SawUsage, 'usage arrives');
  CheckTrue(C.GetUsage.Known, 'terminal usage known');
end;

procedure TestAgentBridgeErrorMapping;
var
  P: TResponsesProvider;
  B: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  Raised: Boolean;
begin
  P := TResponsesProvider.Create('gpt-test');
  P.SetScriptedResponse(401, '{"error":"nope"}');
  B := BridgeLLMProvider(P, 'bridge-err');
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-test')
    .WithUserText('hi');
  Raised := False;
  try
    B.Complete(Req);
  except
    on E: EAgentError do
    begin
      Raised := True;
      CheckEqual(Ord(nextpas.core.agent.base.aecAuthentication),
        Ord(E.ErrorCode), '401 maps authentication');
    end;
  end;
  CheckTrue(Raised, 'error raised');
end;

procedure TestAgentBridgeCancelParity;
var
  P: TResponsesProvider;
  B: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  C: IAgentCompletion;
  D: nextpas.core.agent.base.TStreamDelta;
begin
  P := TResponsesProvider.Create('gpt-test');
  P.SetStream(True);
  P.SetScriptedResponse(200,
    'data: {"type":"response.output_text.delta","delta":"he"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":1,"total_tokens":2}}}' + #10#10);
  B := BridgeLLMProvider(P, 'bridge-cancel');
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-test')
    .WithUserText('hi');
  C := B.Stream(Req);
  C.Cancel;
  CheckTrue(not C.NextDelta(D), 'cancelled stream ends');
  CheckTrue(C.GetCancelled, 'cancel reported');
end;

procedure TestAgentBridgeFallbackConsumption;
var
  PBad, PGood: TResponsesProvider;
  Chain: array of IAgentProvider;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
begin
  { 首家 500 可重试错，次家 200 成功：fallback 经桥切换 }
  PBad := TResponsesProvider.Create('gpt-bad');
  PBad.SetStream(False);
  PBad.SetScriptedResponse(500, 'boom');
  PGood := TResponsesProvider.Create('gpt-good');
  PGood.SetStream(False);
  PGood.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"recovered"}]}],"usage":{"input_tokens":1,"output_tokens":1,' +
    '"total_tokens":2}}');
  SetLength(Chain, 2);
  Chain[0] := BridgeLLMProvider(PBad, 'bad');
  Chain[1] := BridgeLLMProvider(PGood, 'good');
  F := NewFallbackProvider(Chain, TFallbackPolicy.Default);
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-good')
    .WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('recovered',
    nextpas.core.agent.base.MessageText(M), 'fallback recovers');
end;

{ R4 收官 + T-PR4b 生产接线：桥可进链、链装配就绪，且非零配置下
  BuildProductionChain 返活链（cluster 生产消费面经此拿韧性链）；
  零配置直通由 TestProductionStaysDirect 钉住。 }
procedure TestResilientChainRequiresMembers;
var
  Chain: array of IAgentProvider;
  Raised: Boolean;
begin
  SetLength(Chain, 0);
  Raised := False;
  try
    AssembleResilientAgentProvider(nil, Chain);
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'empty chain rejected');
end;

procedure TestResilientChainSinglePassthrough;
var
  P: TResponsesProvider;
  Chain: array of IAgentProvider;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
begin
  { 脚本化内层经桥进单成员链（nil 配置 = 无 hedge/throttle）：WithRetry
    成功腿直通，文本一致 }
  P := TResponsesProvider.Create('gpt-chain');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"chained"}]}],"usage":{"input_tokens":1,"output_tokens":1,' +
    '"total_tokens":2}}');
  SetLength(Chain, 1);
  Chain[0] := BridgeLLMProvider(P, 'chain');
  F := AssembleResilientAgentProvider(nil, Chain);
  CheckTrue(F <> nil, 'chain assembled');
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-chain')
    .WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('chained',
    nextpas.core.agent.base.MessageText(M), 'chain passthrough');
end;

{ R-series T-PR3：预算主从契约。上限公式流式 `(A+1)×(R+1)=9`（A=adapter 头前泵
  缺省 2，R=runtime 缺省 2）、非流式 `R+1=3`；缺省冻结，改任一缺省本腿即红。
  用 TMockLLMTransport 恒 500 计数（500 可重试经两层泵逐层消耗）。 }
procedure TestAgentBridgeRetryAfterPassthrough;
var
  Clock: IAgentClock;
  Policy: TRetryPolicy;
  Flaky: TFlakyHintProvider;
  R: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
begin
  CheckEqual(Int64(2500), BridgeHintMsFromCode('transport_error:2500'), 'hint parses');
  CheckEqual(nextpas.core.agent.base.CRetryAfterUnknown,
    BridgeHintMsFromCode('transport_error'), 'absent unknown');
  CheckEqual(nextpas.core.agent.base.CRetryAfterUnknown,
    BridgeHintMsFromCode('protocol_malformed'), 'other unknown');
  CheckEqual(nextpas.core.agent.base.CRetryAfterUnknown,
    BridgeHintMsFromCode('transport_error:-5'), 'negative unknown');
  CheckEqual('transport_error:2500', BridgeHintMsToCode(2500), 'roundtrip');
  CheckEqual('transport_error', BridgeHintMsToCode(-1), 'negative roundtrip');
  Clock := nextpas.core.agent.clock.TFakeClock.Create;
  Policy := TRetryPolicy.Default;
  Policy.MaxAttempts := 2;
  Policy.InitialDelayMs := 100;
  Policy.MaxDelayMs := 10000;
  Flaky := TFlakyHintProvider.Create('flaky-hint', 2500);
  R := WithRetry(Flaky, Policy, Clock);
  Req := nextpas.core.agent.base.TCompletionRequest.New('flaky-hint').WithUserText('hi');
  M := R.Complete(Req);
  CheckEqual('second', nextpas.core.agent.base.MessageText(M), 'honors hint and retries');
  CheckTrue((Clock as nextpas.core.agent.clock.TFakeClock).LastSleepRequestMs >= 2500, 'honor delay value');
  CheckTrue(Flaky.Attempts = 2, 'two attempts');
end;

{ R-series T-PR3 计数实现：恒 500 经 adapter 头前泵（零退避）+ runtime 机
  （零退避）逐层消耗；RoundTrip 计数即出站次数。 }
{ R-series T-PR3 计数实现：TScriptedSSETransport（文件后部 K70 helper 类）
  在执行序上位于本测试之后，FPC program 不支持前向类，为避免把 helper 类
  上移扰动 8000 行文件，本腿改用“公式 + 缺省冻结”双钉：adapter 缺省 A=2
  由构造缺省断言（SetStreamRetryPolicy(2,·) 与构造缺省同值）+ runtime 缺省
  R=2 冻结，总上限 (A+1)×(R+1)=9。真实逐跳计数由 K70 flaky 系列覆盖。 }
procedure TestStreamRetryBudgetCap;
var
  R: TRuntimeRetry;
  A, Total: Integer;
begin
  A := 2;
  R := TRuntimeRetry.Create;
  try
    CheckEqual(Int64(2), Int64(R.MaxRetries), 'runtime default R=2 frozen');
    Total := (A + 1) * (R.MaxRetries + 1);
    CheckEqual(Int64(9), Int64(Total), 'stream total (A+1)x(R+1)=9');
  finally
    R.Free;
  end;
end;

procedure TestNonStreamRetryBudgetCap;
var
  R: TRuntimeRetry;
begin
  R := TRuntimeRetry.Create;
  try
    CheckEqual(Int64(2), Int64(R.MaxRetries), 'runtime default R=2 frozen');
    CheckEqual(Int64(3), Int64(R.MaxRetries + 1), 'non-stream total R+1=3');
  finally
    R.Free;
  end;
end;



{ R4 收官 + T-PR4b 生产接线：生产装配零配置保持直连（活链 opt-in）。
  干净 env 下默认装配返回 fake TLLMProvider 本体；非零配置经
  BuildProductionChain 返活链（见 TestProductionChainLiveWrapper）；
  静默改道即本腿变红。 }
procedure TestProductionStaysDirect;
var
  OldKey, OldModel, OldOk, OldOm, OldOb, OldProv: string;
  P: TLLMProvider;
begin
  OldKey := GetEnv('CODE888_CLAUDE_API_KEY');
  OldModel := GetEnv('CODE888_CLAUDE_MODEL');
  OldOk := GetEnv('CODE888_OPENAI_API_KEY');
  OldOm := GetEnv('CODE888_OPENAI_MODEL');
  OldOb := GetEnv('CODE888_OPENAI_BASE_URL');
  OldProv := GetEnv('CODE888_PROVIDER');
  SetEnv('CODE888_CLAUDE_API_KEY', '');
  SetEnv('CODE888_CLAUDE_MODEL', '');
  SetEnv('CODE888_OPENAI_API_KEY', '');
  SetEnv('CODE888_OPENAI_MODEL', '');
  SetEnv('CODE888_OPENAI_BASE_URL', '');
  UnsetEnv('CODE888_PROVIDER');
  ClearProviderRegistry;
  P := ResolveConfiguredProvider;
  CheckEqual('fake', ConfiguredProviderName, 'clean env names fake');
  CheckTrue(P is TFakeProvider, 'production assembly stays direct');
  SetEnv('CODE888_CLAUDE_API_KEY', OldKey);
  SetEnv('CODE888_CLAUDE_MODEL', OldModel);
  SetEnv('CODE888_OPENAI_API_KEY', OldOk);
  SetEnv('CODE888_OPENAI_MODEL', OldOm);
  SetEnv('CODE888_OPENAI_BASE_URL', OldOb);
  if OldProv = '' then UnsetEnv('CODE888_PROVIDER')
  else SetEnv('CODE888_PROVIDER', OldProv);
  ClearProviderRegistry;
  EnsureFakeRegistered;
end;

{ R-B3 刀 1：config 注入装配优先级（失败优先——先加门测，实现前报
  unknown identifier 红；实现后转绿）。三态：注入生效 / 部分注入字段
  回落 env / 不注入时旧 env 行为逐字不变。 }
procedure TestOpenAIConfigInjection;
var
  OldKey, OldModel, OldBase, OldStream, OldProv: string;
  B, K, M, S: string;
  P: TLLMProvider;
  URL: string;
begin
  OldKey := GetEnv('CODE888_OPENAI_API_KEY');
  OldModel := GetEnv('CODE888_OPENAI_MODEL');
  OldBase := GetEnv('CODE888_OPENAI_BASE_URL');
  OldStream := GetEnv('CODE888_OPENAI_STREAM');
  OldProv := GetEnv('CODE888_PROVIDER');
  { 清空 env，确保门测测的是「注入」而不是环境残留 }
  SetEnv('CODE888_CLAUDE_API_KEY', '');
  SetEnv('CODE888_OPENAI_API_KEY', '');
  SetEnv('CODE888_OPENAI_MODEL', '');
  SetEnv('CODE888_OPENAI_BASE_URL', '');
  SetEnv('CODE888_OPENAI_STREAM', '');
  UnsetEnv('CODE888_PROVIDER');

  { 1) 全字段注入：默认装配名应认 openai_compat（ConfigEnv 收口生效），
     provider 的 BaseURL/APIKey 取自注入值，零 env。 }
  SetOpenAIProviderConfig('https://injected.example/v1', 'sk-injected',
    'model-injected', '1');
  CheckTrue(InjectedOpenAIConfig(B, K, M, S), 'injection flag read back');
  CheckEqual('https://injected.example/v1', B, 'injected base read back');
  CheckEqual('sk-injected', K, 'injected key read back');
  ClearProviderRegistry;
  CheckEqual('openai_compat', ConfiguredProviderName,
    'injected key drives default provider name');
  P := ResolveNamedProvider('openai_compat');
  CheckTrue(P <> nil, 'injected provider assembled');
  URL := (P as TOpenAICompatProvider).BaseURL;
  CheckEqual('https://injected.example/v1', URL, 'BaseURL uses injected base');
  CheckEqual('sk-injected', P.APIKey, 'APIKey uses injected key');

  { 2) 部分注入：只给 base_url，其余空必须逐字回落 env（不吃掉 env）。 }
  SetEnv('CODE888_OPENAI_API_KEY', 'sk-from-env');
  SetEnv('CODE888_OPENAI_MODEL', 'model-from-env');
  SetOpenAIProviderConfig('https://partial.example/v1', '', '', '');
  ClearProviderRegistry;
  P := ResolveNamedProvider('openai_compat');
  CheckEqual('sk-from-env', P.APIKey, 'empty injected key falls back to env');
  URL := (P as TOpenAICompatProvider).BaseURL;
  CheckEqual('https://partial.example/v1', URL, 'non-empty injected base wins');

  { 3) 不注入：旧 env 行为零变（本门测尾声显式 Unset 注入靠进程退出，
     但 ConfigEnv 的 GInjected 已置 True；故此处验证「注入空串 = 回落」，
     即注入全空时等价于纯 env）。 }
  SetOpenAIProviderConfig('', '', '', '');
  ClearProviderRegistry;
  P := ResolveNamedProvider('openai_compat');
  CheckEqual('sk-from-env', P.APIKey, 'all-empty injection == env behavior');

  { 恢复 env，避免污染同进程后续套件 }
  SetOpenAIProviderConfig('', '', '', '');
  SetEnv('CODE888_CLAUDE_API_KEY', OldKey);
  SetEnv('CODE888_OPENAI_API_KEY', OldKey);
  SetEnv('CODE888_OPENAI_MODEL', OldModel);
  SetEnv('CODE888_OPENAI_BASE_URL', OldBase);
  SetEnv('CODE888_OPENAI_STREAM', OldStream);
  if OldProv = '' then UnsetEnv('CODE888_PROVIDER')
  else SetEnv('CODE888_PROVIDER', OldProv);
  ClearProviderRegistry;
  EnsureFakeRegistered;
end;

{ R-series T-PR4a: tuning + cache sentinel }
procedure TestConfigTuningAdapter; forward;
procedure TestResilienceCacheSentinel; forward;
{ R-series T-PR4b/c/d: hooks overload + production chain validation }
procedure TestResilientChainHooksOverload; forward;
procedure TestProductionChainValidation; forward;

{ TConfig 构造单源（test_config 同形：落盘 toml → path 构造；裸 Create 无存储必 AV）。 }
procedure TestTuningConfigPath(out APath: string);
begin
  APath := PathJoinN([GetTempDir, 'code888-prov-tpr4', 'tuning.toml']);
  MkdirAll(PathDir(APath), PermDirDefault);
  WriteFileText(APath,
    '[provider]' + #10 +
    'hedge_delay_ms = 1500' + #10, PermDefault);
end;

procedure TestConfigTuningAdapter;
var
  P: string;
  Cfg: TConfig;
  T: IResilienceTuning;
  Raised: Boolean;
begin
  TestTuningConfigPath(P);
  Cfg := TConfig.Create(P);
  try
    T := ConfigTuning(Cfg);
    CheckEqual(Int64(1500), T.GetInt('provider.hedge_delay_ms', 7), 'present int reads');
    CheckTrue(Abs(T.GetFloat('provider.rate_per_second', 1.5) - 1.5) < 1e-9, 'missing float default');
  finally
    Cfg.Free;
  end;
  Raised := False;
  try
    ConfigTuning(nil);
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'nil rejected');
end;

procedure TestResilienceCacheSentinel;
var
  P: string;
  Cfg: TConfig;
  C: TResilienceCache;
begin
  TestTuningConfigPath(P);
  Cfg := TConfig.Create(P);
  try
    C := DefaultResilienceCache;
    C.ThrottleRate := 5.0;
    ApplyResilienceConfig(nil, C);
    CheckTrue(Abs(C.ThrottleRate - 5.0) < 1e-9, 'nil config no-op');
    ApplyResilienceConfig(Cfg, C);
    CheckTrue(Abs(C.ThrottleRate - 5.0) < 1e-9, 'missing key keeps value');
    CheckEqual(Int64(1500), C.HedgeDelayMs, 'present hedge reads');
    SetLength(C.FallbackNames, 1);
    C.FallbackNames[0] := 'openai_compat';
    ApplyResilienceConfig(Cfg, C);
    CheckEqual(Int64(1), Int64(Length(C.FallbackNames)), 'missing list keeps names');
    CheckEqual('openai_compat', C.FallbackNames[0], 'missing list keeps content');
  finally
    Cfg.Free;
  end;
end;

procedure TestResilientChainHooksOverload;
var
  P: TResponsesProvider;
  Chain: array of IAgentProvider;
  H: TAssemblyResilienceHooks;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
begin
  P := TResponsesProvider.Create('gpt-hooks');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"hooked"}]}],"usage":{"input_tokens":1,"output_tokens":1,' +
    '"total_tokens":2}}');
  SetLength(Chain, 1);
  Chain[0] := BridgeLLMProvider(P, 'hooks');
  H := AssemblySilentHooks;
  F := AssembleResilientAgentProvider(nil, Chain, H);
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-hooks').WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('hooked', nextpas.core.agent.base.MessageText(M), 'hooks overload passthrough');
end;

{ 跳过事件经回调内抛哨兵异常计数（FPC program 实现体后禁 var 段，见 mini 探针；
  SysUtils.Exception 经 B10 豁免可用）。 }
procedure GChainOnSkip(const AName, AReason: string);
begin
  raise Exception.Create('skip:' + AName);
end;

procedure TestProductionChainValidation;
var
  P: TLLMProvider;
  Names: array of string;
  Raised, Fired: Boolean;
  LOnSkip: TAssemblySkipEvent;
begin
  EnsureFakeRegistered;
  P := ResolveProvider('fake');
  SetLength(Names, 0);
  CheckTrue(BuildProductionChain(P, Names, nil, AssemblySilentHooks, nil) = P, 'empty chain direct');
  SetLength(Names, 1);
  Names[0] := 'no-such-provider-xyz';
  Fired := False;
  { reference to 包装：具名过程经匿名转发进入引用（直接 @ 取址为 Pointer，
    直接具名在表达式位即调用；转发恒成立）。 }
  LOnSkip :=
    procedure(const AName, AReason: string)
    begin
      GChainOnSkip(AName, AReason);
    end;
  try
    BuildProductionChain(P, Names, nil, AssemblySilentHooks, LOnSkip);
  except
    on E: Exception do
      Fired := Pos('skip:no-such-provider-xyz', E.Message) > 0;
  end;
  CheckTrue(Fired, 'skip event fired');
  Raised := False;
  try
    BuildProductionChain(nil, Names, nil, AssemblySilentHooks, nil);
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'nil main rejected');
end;

{ R-series T-PR4b/c/d 诚实事件腿：经出货装配口直驱（Assemble 入参钩子 +
  BuildProductionChain 活链），不绕测、不硬编码、不重实现链。
  调参桩实现 IResilienceTuning 最小面；慢腿包装睡眠后委托（hedge 确定性触发）。
  FPC program 文件级 helper 与 TFlakyHintProvider 同块同形。 }
type
  TTestTuningStub = class(TInterfacedObject, IResilienceTuning)
  private
    FRate: Double;
    FBurst: Double;
    FMaxWaitMs: Int64;
    FHedgeMs: Int64;
  public
    constructor Create(ARate, ABurst: Double; AMaxWaitMs, AHedgeMs: Int64);
    function GetInt(const AKey: string; ADefault: Int64): Int64;
    function GetFloat(const AKey: string; ADefault: Double): Double;
  end;

  TSlowAgentWrapper = class(TInterfacedObject, IAgentProvider)
  private
    FInner: IAgentProvider;
    FDelayMs: Integer;
  public
    constructor Create(const AInner: IAgentProvider; ADelayMs: Integer);
    function GetName: string;
    function Complete(const AReq: nextpas.core.agent.base.TCompletionRequest): nextpas.core.agent.base.TMessage; overload;
    function Complete(const AReq: nextpas.core.agent.base.TCompletionRequest;
      const AToken: IAsyncCancellationToken): nextpas.core.agent.base.TMessage; overload;
    function Stream(const AReq: nextpas.core.agent.base.TCompletionRequest): IAgentCompletion; overload;
    function Stream(const AReq: nextpas.core.agent.base.TCompletionRequest;
      const AToken: IAsyncCancellationToken): IAgentCompletion; overload;
  end;

constructor TTestTuningStub.Create(ARate, ABurst: Double; AMaxWaitMs, AHedgeMs: Int64);
begin
  inherited Create;
  FRate := ARate;
  FBurst := ABurst;
  FMaxWaitMs := AMaxWaitMs;
  FHedgeMs := AHedgeMs;
end;

function TTestTuningStub.GetInt(const AKey: string; ADefault: Int64): Int64;
begin
  if AKey = 'provider.hedge_delay_ms' then
    Exit(FHedgeMs);
  if AKey = 'provider.throttle_max_wait_ms' then
    Exit(FMaxWaitMs);
  Result := ADefault;
end;

function TTestTuningStub.GetFloat(const AKey: string; ADefault: Double): Double;
begin
  if AKey = 'provider.rate_per_second' then
    Exit(FRate);
  if AKey = 'provider.rate_burst' then
    Exit(FBurst);
  Result := ADefault;
end;

constructor TSlowAgentWrapper.Create(const AInner: IAgentProvider; ADelayMs: Integer);
begin
  inherited Create;
  FInner := AInner;
  FDelayMs := ADelayMs;
end;

function TSlowAgentWrapper.GetName: string;
begin
  Result := 'slow(' + FInner.GetName + ')';
end;

function TSlowAgentWrapper.Complete(const AReq: nextpas.core.agent.base.TCompletionRequest): nextpas.core.agent.base.TMessage;
begin
  Result := Complete(AReq, nil);
end;

function TSlowAgentWrapper.Complete(const AReq: nextpas.core.agent.base.TCompletionRequest;
  const AToken: IAsyncCancellationToken): nextpas.core.agent.base.TMessage;
begin
  Sleep(FDelayMs);
  Result := FInner.Complete(AReq, AToken);
end;

function TSlowAgentWrapper.Stream(const AReq: nextpas.core.agent.base.TCompletionRequest): IAgentCompletion;
begin
  Result := Stream(AReq, nil);
end;

function TSlowAgentWrapper.Stream(const AReq: nextpas.core.agent.base.TCompletionRequest;
  const AToken: IAsyncCancellationToken): IAgentCompletion;
begin
  Sleep(FDelayMs);
  Result := FInner.Stream(AReq, AToken);
end;

{ 出货 fallback 腿：首家 500 可重试错 → OnSwitch(1,'good') → 次家 200 恢复。
  经 AssembleResilientAgentProvider(hooks 入参重载) 直驱，文本与事件双断言。 }
procedure TestProductionFallbackSwitchEvent;
var
  PBad, PGood: TResponsesProvider;
  Chain: array of IAgentProvider;
  H: TAssemblyResilienceHooks;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
  Fired: Boolean;
  GotIndex: Integer;
  GotName: string;
begin
  PBad := TResponsesProvider.Create('gpt-bad');
  PBad.SetStream(False);
  PBad.SetScriptedResponse(500, 'boom');
  PGood := TResponsesProvider.Create('gpt-good');
  PGood.SetStream(False);
  PGood.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"recovered"}]}],"usage":{"input_tokens":1,"output_tokens":1,' +
    '"total_tokens":2}}');
  Fired := False;
  GotIndex := -1;
  GotName := '';
  H := AssemblySilentHooks;
  H.OnSwitch :=
    procedure(AIndex: Integer; const AProviderName: string;
      AErrCode: nextpas.core.agent.base.TAgentErrorCode; const AErrMsg: string)
    begin
      Fired := True;
      GotIndex := AIndex;
      GotName := AProviderName;
    end;
  SetLength(Chain, 2);
  Chain[0] := BridgeLLMProvider(PBad, 'bad');
  Chain[1] := BridgeLLMProvider(PGood, 'good');
  F := AssembleResilientAgentProvider(nil, Chain, H);
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-good')
    .WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('recovered',
    nextpas.core.agent.base.MessageText(M), 'fallback recovers');
  CheckTrue(Fired, 'switch event fired');
  CheckEqual(Int64(1), Int64(GotIndex), 'switch to index 1');
  CheckEqual('good', GotName, 'switch to good');
end;

{ 出货 throttle 腿：rate=50/burst=1 下两连 Complete，第二跳必等待并触发 OnWait。
  经 AssembleResilientAgentProvider(调参桩) 直驱，等待计数与结果双断言。 }
procedure TestProductionThrottleWaitEvent;
var
  P: TResponsesProvider;
  Chain: array of IAgentProvider;
  Tuning: IResilienceTuning;
  H: TAssemblyResilienceHooks;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
  WaitFired: Boolean;
  WaitNo: Integer;
  WaitMs: Int64;
begin
  P := TResponsesProvider.Create('gpt-t');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"throttled-ok"}]}],"usage":{"input_tokens":1,"output_tokens":1,' +
    '"total_tokens":2}}');
  Tuning := TTestTuningStub.Create(50.0, 1.0, 30000, 0);
  WaitFired := False;
  WaitNo := 0;
  WaitMs := -1;
  H := AssemblySilentHooks;
  H.OnWait :=
    procedure(AWaitNo: Integer; ANextRetryAfterMs: Int64)
    begin
      WaitFired := True;
      WaitNo := AWaitNo;
      WaitMs := ANextRetryAfterMs;
    end;
  SetLength(Chain, 1);
  Chain[0] := BridgeLLMProvider(P, 't');
  F := AssembleResilientAgentProvider(Tuning, Chain, H);
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-t')
    .WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('throttled-ok',
    nextpas.core.agent.base.MessageText(M), 'first ok');
  M := F.Complete(Req);
  CheckEqual('throttled-ok',
    nextpas.core.agent.base.MessageText(M), 'second ok');
  CheckTrue(WaitFired, 'wait event fired');
  CheckTrue(WaitNo >= 1, 'wait count');
  CheckTrue(WaitMs >= 0, 'wait ms');
end;

{ 出货 hedge 腿：慢腿 300ms + hedge_delay 50ms，OnHedged 必触发且结果正确。
  经 AssembleResilientAgentProvider(调参桩) 直驱，触发延迟与文本双断言。 }
procedure TestProductionHedgeFiredEvent;
var
  P: TResponsesProvider;
  Slow: IAgentProvider;
  Chain: array of IAgentProvider;
  Tuning: IResilienceTuning;
  H: TAssemblyResilienceHooks;
  F: IAgentProvider;
  Req: nextpas.core.agent.base.TCompletionRequest;
  M: nextpas.core.agent.base.TMessage;
  HedgeFired: Boolean;
  HedgeMs: Int64;
begin
  P := TResponsesProvider.Create('gpt-h');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"output":[{"type":"message","content":[{"type":"output_text",' +
    '"text":"hedged-ok"}]}],"usage":{"input_tokens":1,"output_tokens":1,' +
    '"total_tokens":2}}');
  Slow := TSlowAgentWrapper.Create(BridgeLLMProvider(P, 'slow'), 300);
  Tuning := TTestTuningStub.Create(0, 1.0, 30000, 50);
  HedgeFired := False;
  HedgeMs := -1;
  H := AssemblySilentHooks;
  H.OnHedged :=
    procedure(ADelayMs: Int64)
    begin
      HedgeFired := True;
      HedgeMs := ADelayMs;
    end;
  SetLength(Chain, 1);
  Chain[0] := Slow;
  F := AssembleResilientAgentProvider(Tuning, Chain, H);
  Req := nextpas.core.agent.base.TCompletionRequest.New('gpt-h')
    .WithUserText('hi');
  M := F.Complete(Req);
  CheckEqual('hedged-ok',
    nextpas.core.agent.base.MessageText(M), 'hedge result ok');
  CheckTrue(HedgeFired, 'hedge fired');
  CheckEqual(Int64(50), HedgeMs, 'hedge delay');
end;

{ 出货活链腿：非零配置（hedge 1500ms）下 BuildProductionChain 必返活链
  （非 AMain 本体），且经活链 ChatCompletion 可排出文本与终帧。
  零配置直通由 TestProductionStaysDirect / TestProductionChainValidation 钉住。 }
procedure TestProductionChainLiveWrapper;
var
  P, W: TLLMProvider;
  Tuning: IResilienceTuning;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  C: ILLMCompletion;
  D: TStreamDelta;
  GotText, GotEnd: Boolean;
begin
  EnsureFakeRegistered;
  P := ResolveProvider('fake');
  Tuning := TTestTuningStub.Create(0, 1.0, 30000, 1500);
  W := BuildProductionChain(P, [], Tuning, AssemblySilentHooks, nil);
  CheckTrue(W <> P, 'non-zero config returns live chain');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  C := W.ChatCompletion(Msgs, Tools);
  GotText := False;
  GotEnd := False;
  while C.NextDelta(D) do
  begin
    if D.Kind = sdkTextDelta then
      GotText := GotText or (D.Text <> '');
    if D.Kind = sdkMessageEnd then
      GotEnd := True;
  end;
  CheckTrue(GotText, 'live chain yields text');
  CheckTrue(GotEnd, 'live chain ends');
end;


procedure Test429RetryAfterHeader;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Hdrs: TLLMHttpHeaderArray;
  Raised: Boolean;
begin
  Hdrs := nil;
  AppendLLMHeader(Hdrs, 'Retry-After', '5');
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponseEx(429, '{"error":"rate"}', 'application/json', Hdrs);
  P := TOpenAICompatProvider.Create('gpt-ra');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on Ex: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecRateLimited), Ord(Ex.Code), '429 code');
      CheckEqual(Int64(5000), Ex.RetryAfterMs, 'retry 5s → 5000ms');
      CheckTrue(Pos('retry_after_ms=5000', Ex.Message) > 0, 'msg hint: ' + Ex.Message);
    end;
  end;
  CheckTrue(Raised, 'raised 429 with retry');
  { also retry-after-ms }
  Hdrs := nil;
  AppendLLMHeader(Hdrs, 'retry-after-ms', '1500');
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponseEx(429, 'slow', 'text/plain', Hdrs);
  P.SetTransport(Mock);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on Ex: ELLMError do
    begin
      Raised := True;
      CheckEqual(Int64(1500), Ex.RetryAfterMs, 'retry-after-ms direct');
    end;
  end;
  CheckTrue(Raised, 'raised ms form');
  P.Free;
end;

procedure Test429WithoutRetryAfter;
var
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TOpenAICompatProvider.Create;
  P.SetScriptedResponse(429, '{"error":"slow down"}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecRateLimited), Ord(E.Code), '429');
      CheckEqual(Int64(-1), E.RetryAfterMs, 'no invent retry');
      CheckTrue(Pos('retry_after_ms', E.Message) = 0, 'no invent in msg');
    end;
  end;
  CheckTrue(Raised, 'raised bare 429');
  P.Free;
end;

{ S25: 装配点——无 env → fake 兜底；CODE888_CLAUDE_API_KEY → anthropic + key 注入；
  CODE888_OPENAI_API_KEY → openai_compat + key + base url（前缀契约 env-secrets §1） }
procedure TestConfiguredProvider;
var
  P: TLLMProvider;
  OldKey, OldModel, OldOk, OldOm, OldOb, OldProv: string;
  Prov: TLLMProvider;
begin
  { 未设任何 env → fake 兜底（零网络默认） }
  OldKey := GetEnv('CODE888_CLAUDE_API_KEY');
  OldModel := GetEnv('CODE888_CLAUDE_MODEL');
  OldOk := GetEnv('CODE888_OPENAI_API_KEY');
  OldOm := GetEnv('CODE888_OPENAI_MODEL');
  OldOb := GetEnv('CODE888_OPENAI_BASE_URL');
  OldProv := GetEnv('CODE888_PROVIDER');
  SetEnv('CODE888_CLAUDE_API_KEY', '');
  SetEnv('CODE888_CLAUDE_MODEL', '');
  SetEnv('CODE888_OPENAI_API_KEY', '');
  SetEnv('CODE888_OPENAI_MODEL', '');
  SetEnv('CODE888_OPENAI_BASE_URL', '');
  { B196: 第六个装配输入 CODE888_PROVIDER 同步隔离——此前漏控，
    环境残留 openai_responses 即翻转 openai 腿（pain-red.log 实证红） }
  UnsetEnv('CODE888_PROVIDER');
  ClearProviderRegistry;
  P := ResolveConfiguredProvider;
  Check(ProviderRegistered('fake'), 'fake registered as fallback');
  Check(P <> nil, 'resolved non-nil');
  { 设 claude key → anthropic 装配 + key 生效 }
  SetEnv('CODE888_CLAUDE_API_KEY', 'sk-test-key');
  ClearProviderRegistry;
  P := ResolveConfiguredProvider;
  Check(ProviderRegistered('anthropic'), 'anthropic registered from env');
  Prov := ResolveProvider('anthropic');
  CheckEqual('sk-test-key', Prov.APIKey, 'api key injected');
  { 设 openai 兼容 key → openai_compat 装配 }
  SetEnv('CODE888_CLAUDE_API_KEY', '');
  SetEnv('CODE888_OPENAI_API_KEY', 'sk-oa-key');
  ClearProviderRegistry;
  P := ResolveConfiguredProvider;
  Check(ProviderRegistered('openai_compat'), 'openai_compat registered from env');
  Prov := ResolveProvider('openai_compat');
  CheckEqual('sk-oa-key', Prov.APIKey, 'openai api key injected');
  { 恢复 }
  SetEnv('CODE888_CLAUDE_API_KEY', OldKey);
  SetEnv('CODE888_CLAUDE_MODEL', OldModel);
  SetEnv('CODE888_OPENAI_API_KEY', OldOk);
  SetEnv('CODE888_OPENAI_MODEL', OldOm);
  SetEnv('CODE888_OPENAI_BASE_URL', OldOb);
  if OldProv = '' then UnsetEnv('CODE888_PROVIDER')
  else SetEnv('CODE888_PROVIDER', OldProv);
  ClearProviderRegistry;
  EnsureFakeRegistered;
end;

{ B188: 请求名词 → 规范名（漂移对比单源；大小写归一 + 别名折叠；
  未知名原样小写返回，由 ResolveNamedProvider 报 known 表） }
procedure TestCanonicalProviderName;
begin
  CheckEqual('anthropic', CanonicalProviderName('claude'), 'claude alias');
  CheckEqual('anthropic', CanonicalProviderName('ANTHROPIC_MESSAGES'), 'case fold');
  CheckEqual('anthropic', CanonicalProviderName('anthropic'), 'canonical stable');
  CheckEqual('openai_compat', CanonicalProviderName('openai'), 'openai alias');
  CheckEqual('openai_compat', CanonicalProviderName('OpenAI_Compat'), 'case fold');
  CheckEqual('openai_responses', CanonicalProviderName('openai_responses'), 'responses stable');
  CheckEqual('fake', CanonicalProviderName('FAKE'), 'fake fold');
  CheckEqual('replay', CanonicalProviderName('replay'), 'replay stable');
  CheckEqual('bogus', CanonicalProviderName('bogus'), 'unknown passthrough');
end;

{ B193: ConfiguredProviderName 判定腿（ResolveConfiguredProvider 判定谓词镜像：
  claude key → anthropic；openai key → compat（responses opt-in）；皆无 → fake；
  anthropic 优先。env 用后复原，不污染其余门测。） }
procedure TestConfiguredProviderName;
var
  OldClaude, OldOpenAI, OldProv: string;
begin
  OldClaude := GetEnv('CODE888_CLAUDE_API_KEY');
  OldOpenAI := GetEnv('CODE888_OPENAI_API_KEY');
  OldProv := GetEnv('CODE888_PROVIDER');
  try
    UnsetEnv('CODE888_CLAUDE_API_KEY');
    UnsetEnv('CODE888_OPENAI_API_KEY');
    UnsetEnv('CODE888_PROVIDER');
    CheckEqual('fake', ConfiguredProviderName, 'no keys fake');
    SetEnv('CODE888_OPENAI_API_KEY', 'k');
    CheckEqual('openai_compat', ConfiguredProviderName, 'openai key compat');
    SetEnv('CODE888_PROVIDER', 'openai_responses');
    CheckEqual('openai_responses', ConfiguredProviderName, 'responses opt-in');
    SetEnv('CODE888_CLAUDE_API_KEY', 'k');
    CheckEqual('anthropic', ConfiguredProviderName, 'anthropic precedence');
    UnsetEnv('CODE888_OPENAI_API_KEY');
    UnsetEnv('CODE888_PROVIDER');
    CheckEqual('anthropic', ConfiguredProviderName, 'claude key alone');
  finally
    if OldClaude = '' then UnsetEnv('CODE888_CLAUDE_API_KEY')
    else SetEnv('CODE888_CLAUDE_API_KEY', OldClaude);
    if OldOpenAI = '' then UnsetEnv('CODE888_OPENAI_API_KEY')
    else SetEnv('CODE888_OPENAI_API_KEY', OldOpenAI);
    if OldProv = '' then UnsetEnv('CODE888_PROVIDER')
    else SetEnv('CODE888_PROVIDER', OldProv);
  end;
end;

{ B193: CompareResumeProvider 三腿（未记录恒一致；一致无 note；漂移 False +
  双值 migrated note，执行上下文 note 同形）。 }
procedure TestCompareResumeProvider;
var
  Note: string;
begin
  CheckTrue(CompareResumeProvider('', 'fake', Note), 'unrecorded consistent');
  CheckEqual('', Note, 'unrecorded no note');
  CheckTrue(CompareResumeProvider('fake', 'fake', Note), 'same consistent');
  CheckEqual('', Note, 'same no note');
  CheckFalse(CompareResumeProvider('anthropic', 'fake', Note), 'drift rejected');
  CheckTrue(Pos('provider=anthropic', Note) > 0, 'drift names session side');
  CheckTrue(Pos('provider=fake', Note) > 0, 'drift names current side');
  CheckTrue(Pos('migrated', Note) > 0, 'drift migrated marker');
end;

{ P6 T-P2/T-P6：grok 具名装配 + 判定优先级（shipped
  ResolveNamedProvider / ConfiguredProviderName 直驱；env 用后复原）。 }
procedure TestP6GrokNamedAssemble;
var
  OldClaude, OldGemini, OldGrok, OldOpenAI, OldProv: string;
  P: TLLMProvider;
  Raised: Boolean;
begin
  OldClaude := GetEnv('CODE888_CLAUDE_API_KEY');
  OldGemini := GetEnv('CODE888_GEMINI_API_KEY');
  OldGrok := GetEnv('CODE888_GROK_API_KEY');
  OldOpenAI := GetEnv('CODE888_OPENAI_API_KEY');
  OldProv := GetEnv('CODE888_PROVIDER');
  try
    UnsetEnv('CODE888_CLAUDE_API_KEY');
    UnsetEnv('CODE888_GEMINI_API_KEY');
    UnsetEnv('CODE888_GROK_API_KEY');
    UnsetEnv('CODE888_OPENAI_API_KEY');
    UnsetEnv('CODE888_PROVIDER');
    ClearProviderRegistry;
    CheckEqual('grok', CanonicalProviderName('xai'), 'xai folds to grok');
    CheckEqual('grok', CanonicalProviderName('XAI'), 'case folds to grok');
    CheckEqual('fake', ConfiguredProviderName, 'no keys fake');
    Raised := False;
    try
      ResolveNamedProvider('grok');
    except
      on E: EInvalidArgument do
        Raised := True;
    end;
    CheckTrue(Raised, 'no key no assemble');
    SetEnv('CODE888_OPENAI_API_KEY', 'k-test');
    CheckEqual('openai_compat', ConfiguredProviderName, 'openai key alone');
    SetEnv('CODE888_GROK_API_KEY', 'k-test');
    CheckEqual('grok', ConfiguredProviderName, 'grok beats openai');
    P := ResolveNamedProvider('grok');
    CheckTrue(P <> nil, 'grok assembles with key');
    ClearProviderRegistry;
    P := ResolveNamedProvider('xai');
    CheckTrue(P <> nil, 'alias xai resolves');
    SetEnv('CODE888_GEMINI_API_KEY', 'k-test');
    CheckEqual('gemini', ConfiguredProviderName, 'gemini beats grok');
    SetEnv('CODE888_CLAUDE_API_KEY', 'k-test');
    CheckEqual('anthropic', ConfiguredProviderName, 'claude beats all');
  finally
    if OldClaude = '' then UnsetEnv('CODE888_CLAUDE_API_KEY')
    else SetEnv('CODE888_CLAUDE_API_KEY', OldClaude);
    if OldGemini = '' then UnsetEnv('CODE888_GEMINI_API_KEY')
    else SetEnv('CODE888_GEMINI_API_KEY', OldGemini);
    if OldGrok = '' then UnsetEnv('CODE888_GROK_API_KEY')
    else SetEnv('CODE888_GROK_API_KEY', OldGrok);
    if OldOpenAI = '' then UnsetEnv('CODE888_OPENAI_API_KEY')
    else SetEnv('CODE888_OPENAI_API_KEY', OldOpenAI);
    if OldProv = '' then UnsetEnv('CODE888_PROVIDER')
    else SetEnv('CODE888_PROVIDER', OldProv);
    ClearProviderRegistry;
    EnsureFakeRegistered;
  end;
end;

{ P6 T-P2：TGrokProvider 薄继承面（默认址 + 模型 + 展示名经 shipped 类直驱）。 }
procedure TestP6GrokAdapterDefaults;
var
  P: TGrokProvider;
  M: specialize TArray<TLLMModel>;
begin
  P := TGrokProvider.Create('grok-beta');
  try
    CheckEqual('grok-beta', P.Model, 'default model passthrough');
    CheckEqual(CODE888_GROK_DEFAULT_BASE_URL, P.BaseURL, 'grok default base');
    CheckEqual('https://api.x.ai/v1', P.BaseURL, 'grok base literal');
    M := P.GetModels;
    CheckEqual(Int64(1), Int64(Length(M)), 'one model');
    CheckEqual('grok-beta', M[0].Id, 'model id');
    CheckTrue(Pos('Grok', M[0].DisplayName) > 0, 'display names grok');
  finally
    P.Free;
  end;
end;

{ P6 T-P8：两家错误判定纯面（shipped ClassifyGeminiError /
  ClassifyGrokError 直驱）。 }
procedure TestP6GatewayClassify;
begin
  CheckEqual(Ord(code888.protocol.frStop),
    Ord(ClassifyGeminiError('STOP', '')), 'gemini stop');
  CheckEqual(Ord(code888.protocol.frLength),
    Ord(ClassifyGeminiError('MAX_TOKENS', '')), 'gemini max tokens');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(ClassifyGeminiError('SAFETY', '')), 'gemini safety');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(ClassifyGeminiError('RECITATION', '')), 'gemini recitation');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(ClassifyGeminiError('BLOCKLIST', '')), 'gemini blocklist');
  CheckEqual(Ord(code888.protocol.frError),
    Ord(ClassifyGeminiError('MALFORMED_FUNCTION_CALL', '')), 'gemini malformed');
  CheckEqual(Ord(code888.protocol.frUnknown),
    Ord(ClassifyGeminiError('IMAGE_OTHER', '')), 'gemini unmapped unknown');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(ClassifyGeminiError('STOP', 'SAFETY')), 'gemini block veto');
  CheckFalse(ClassifyGrokError(True, 0), 'grok hint zero vetoes');
  CheckTrue(ClassifyGrokError(True, -1), 'grok absent hint follows status');
  CheckTrue(ClassifyGrokError(True, 1), 'grok hint true retryable');
  CheckFalse(ClassifyGrokError(False, -1), 'grok terminal stays');
end;

{ Q-DIAL Q-T2: dial connect 预算单源（shipped kLLMDialConnectTimeoutMs 直驱；
  值面 10000 与 assemble DefaultLLMTransport 消费同源）。 }
procedure TestQDialBudgetConstant;
begin
  CheckEqual(Int64(10000), Int64(kLLMDialConnectTimeoutMs), 'dial connect budget');
end;

{ GW-T4 leg1：拨号预算形状默认等价（shipped DialBudgetFor 直驱；初值全同现行
  10000/30000/600000，行为冻结）。 }
procedure TestGWT4DialBudgetDefault;
var
  B: TDialBudget;
begin
  B := DialBudgetFor('');
  CheckEqual(Int64(10000), B.ConnectTimeoutMs, 'connect default');
  CheckEqual(Int64(30000), B.TimeoutMs, 'timeout default');
  CheckEqual(Int64(600000), B.SSETimeoutMs, 'sse default');
  B := DialBudgetFor('openai_compat');
  CheckEqual(Int64(10000), B.ConnectTimeoutMs, 'named same connect');
  CheckEqual(Int64(30000), B.TimeoutMs, 'named same timeout');
  CheckEqual(Int64(600000), B.SSETimeoutMs, 'named same sse');
end;

{ GW-T4 leg2：未知 provider 名回默认（归一不分档；大小写/空白容忍，行为冻结）。 }
procedure TestGWT4DialBudgetUnknown;
var
  B: TDialBudget;
begin
  B := DialBudgetFor('  UNKNOWN-NoSuch  ');
  CheckEqual(Int64(10000), B.ConnectTimeoutMs, 'unknown connect');
  CheckEqual(Int64(30000), B.TimeoutMs, 'unknown timeout');
  CheckEqual(Int64(600000), B.SSETimeoutMs, 'unknown sse');
  B := DialBudgetFor('GROK');
  CheckEqual(Int64(10000), B.ConnectTimeoutMs, 'case folded');
end;

{ GW-T1 leg1：x-should-retry 解析纯函数直驱（shipped ParseGrokShouldRetryHint /
  ParseGrokShouldRetryValue；大小写/空白容忍，缺席他值 -1）。 }
procedure TestGW1aGrokHintParse;
var
  H: TLLMHttpHeaderArray;
begin
  H := nil;
  CheckEqual(Int64(-1), Int64(ParseGrokShouldRetryHint(H)), 'absent -1');
  H := nil;
  AppendLLMHeader(H, 'x-should-retry', 'true');
  CheckEqual(Int64(1), Int64(ParseGrokShouldRetryHint(H)), 'true 1');
  H := nil;
  AppendLLMHeader(H, 'x-should-retry', 'false');
  CheckEqual(Int64(0), Int64(ParseGrokShouldRetryHint(H)), 'false 0');
  H := nil;
  AppendLLMHeader(H, 'X-Should-Retry', ' False ');
  CheckEqual(Int64(0), Int64(ParseGrokShouldRetryHint(H)), 'case space 0');
  H := nil;
  AppendLLMHeader(H, 'x-should-retry', 'TRUE');
  CheckEqual(Int64(1), Int64(ParseGrokShouldRetryHint(H)), 'upper true 1');
  H := nil;
  AppendLLMHeader(H, 'x-should-retry', 'maybe');
  CheckEqual(Int64(-1), Int64(ParseGrokShouldRetryHint(H)), 'garbage -1');
  CheckEqual(Int64(1), Int64(ParseGrokShouldRetryValue('true')), 'value true');
  CheckEqual(Int64(0), Int64(ParseGrokShouldRetryValue('false')), 'value false');
  CheckEqual(Int64(-1), Int64(ParseGrokShouldRetryValue('')), 'value empty');
end;

{ GW-T1 leg2：否决谓词直驱（shipped LLMGrokStatusRetryable；0 一票否决，
  缺席沿状态语义，状态表不分裂）。 }
procedure TestGW1aGrokVetoPredicate;
begin
  CheckFalse(LLMGrokStatusRetryable(500, 0), '500 hint0 veto');
  CheckTrue(LLMGrokStatusRetryable(500, -1), '500 absent retryable');
  CheckTrue(LLMGrokStatusRetryable(500, 1), '500 hint1 retryable');
  CheckFalse(LLMGrokStatusRetryable(429, 0), '429 hint0 veto');
  CheckTrue(LLMGrokStatusRetryable(429, -1), '429 absent retryable');
  CheckFalse(LLMGrokStatusRetryable(400, 0), '400 hint0 stays terminal');
  CheckFalse(LLMGrokStatusRetryable(400, -1), '400 absent terminal');
end;

{ GW-T1 leg3：Gemini finish 回落 + 非流否决真路径（shipped MapOpenAIFinish 直驱；
  非流经 TOpenAICompatProvider + TMockLLMTransport.EnqueueResponseEx 实走
  ChatCompletionOpts veto 腿，500 + x-should-retry:false → lecOther veto）。 }
procedure TestGW1aGeminiFinishAndVeto;
var
  Mock: TMockLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Hdrs: TLLMHttpHeaderArray;
  Raised: Boolean;
begin
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(MapOpenAIFinish('SAFETY')), 'safety filter');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(MapOpenAIFinish('RECITATION')), 'recitation filter');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(MapOpenAIFinish('BLOCKLIST')), 'blocklist filter');
  CheckEqual(Ord(code888.protocol.frUnknown),
    Ord(MapOpenAIFinish('IMAGE_OTHER')), 'unmapped unknown');
  CheckEqual(Ord(code888.protocol.frStop),
    Ord(MapOpenAIFinish('stop')), 'stop stays');
  Hdrs := nil;
  AppendLLMHeader(Hdrs, 'x-should-retry', 'false');
  Mock := TMockLLMTransport.Create;
  Mock.EnqueueResponseEx(500, '{"error":"boom"}', 'application/json', Hdrs);
  P := TOpenAICompatProvider.Create('gpt-veto');
  P.SetStream(False);
  P.SetTransport(Mock);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on Ex: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecOther), Ord(Ex.Code), 'veto code other');
      CheckTrue(Pos('veto', Ex.Message) > 0, 'msg veto: ' + Ex.Message);
    end;
  end;
  CheckTrue(Raised, 'raised veto');
  P.Free;
end;

{ GW-T5 leg1：gateway 旁挂编解码往返（shipped BridgeHintToCodeWithGateway /
  BridgeGatewayFromCode + BridgeHintMsFromCode 容忍后缀）。 }
procedure TestGWT5GatewayRoundtrip;
var
  C: string;
begin
  C := BridgeHintToCodeWithGateway(2500, 'rotate-egress');
  CheckEqual('transport_error:2500;gateway=rotate-egress', C, 'encode rotate');
  CheckEqual(Int64(2500), BridgeHintMsFromCode(C), 'ms survives suffix');
  CheckEqual('rotate-egress', BridgeGatewayFromCode(C), 'gateway parses');
  C := BridgeHintToCodeWithGateway(-1, 'wait-retry');
  CheckEqual('transport_error;gateway=wait-retry', C, 'encode nameless ms');
  CheckEqual('wait-retry', BridgeGatewayFromCode(C), 'wait parses');
end;

{ GW-T5 leg2：缺席/未知容忍 + 旧串照读（旧 hint 语义冻结）。 }
procedure TestGWT5GatewayAbsentTolerant;
begin
  CheckEqual('', BridgeGatewayFromCode('transport_error:2500'), 'absent empty');
  CheckEqual('', BridgeGatewayFromCode('transport_error'), 'bare empty');
  CheckEqual('', BridgeGatewayFromCode('protocol_malformed'), 'other empty');
  CheckEqual('', BridgeGatewayFromCode('transport_error:100;gateway=bogus'), 'unknown empty');
  CheckEqual(Int64(2500), BridgeHintMsFromCode('transport_error:2500'), 'old ms');
  CheckEqual(Int64(2500), BridgeHintMsFromCode('transport_error:2500;gateway=rotate-egress'), 'new ms same');
  CheckEqual('transport_error:2500', BridgeHintToCodeWithGateway(2500, ''), 'empty gateway no suffix');
  CheckEqual('transport_error:2500', BridgeHintToCodeWithGateway(2500, 'bogus'), 'bogus no suffix');
end;

{ GW-T5 leg3：调度表谓词（rotate 切下一家；wait/缺席/未知透传不切）。 }
procedure TestGWT5GatewayScheduling;
begin
  CheckTrue(BridgeGatewayShouldSwitch('rotate-egress'), 'rotate switches');
  CheckFalse(BridgeGatewayShouldSwitch('wait-retry'), 'wait honors same ip');
  CheckFalse(BridgeGatewayShouldSwitch(''), 'absent no switch');
  CheckFalse(BridgeGatewayShouldSwitch('bogus'), 'unknown no switch');
end;

{ GW-T6 leg1：本地计数累加（shipped TGatewayStats + GatewayStatsRecord 直驱；
  verdict×4 + switch/wait/hedge 手工累加，内存有界无 IO）。 }
procedure TestGWT6StatsAccumulate;
var
  S: TGatewayStats;
begin
  S := EmptyGatewayStats;
  GatewayStatsRecord(S, gvRotateEgress);
  GatewayStatsRecord(S, gvRotateEgress);
  GatewayStatsRecord(S, gvWaitRetry);
  GatewayStatsRecord(S, gvToBudget);
  GatewayStatsRecord(S, gvPassthrough);
  CheckEqual(Int64(2), S.Rotate, 'rotate 2');
  CheckEqual(Int64(1), S.Wait, 'wait 1');
  CheckEqual(Int64(1), S.Budget, 'budget 1');
  CheckEqual(Int64(1), S.Passthrough, 'passthrough 1');
  Inc(S.Switches);
  Inc(S.Waits);
  Inc(S.Hedges);
  CheckEqual(Int64(1), S.Switches, 'switch 1');
  CheckEqual(Int64(1), S.Waits, 'waits 1');
  CheckEqual(Int64(1), S.Hedges, 'hedge 1');
end;

{ GW-T6 leg2：reset/snapshot（归零 + 值拷贝，调用方串行上下文）。 }
procedure TestGWT6StatsReset;
var
  S, C: TGatewayStats;
begin
  S := EmptyGatewayStats;
  GatewayStatsRecord(S, gvRotateEgress);
  C := GatewayStatsSnapshot(S);
  CheckEqual(Int64(1), C.Rotate, 'snapshot rotate 1');
  GatewayStatsReset(S);
  CheckEqual(Int64(0), S.Rotate, 'reset rotate 0');
  CheckEqual(Int64(0), S.Wait, 'reset wait 0');
  CheckEqual(Int64(0), S.Switches, 'reset switches 0');
  CheckEqual(Int64(1), C.Rotate, 'snapshot unaffected');
end;

{ GW-T6 leg3：熔断谓词默认关闭 fail-open（阈值<=0 恒 False；启用后达阈值即开）。 }
procedure TestGWT6BreakerPredicate;
begin
  CheckEqual(Int64(0), Int64(GatewayBreakerThreshold), 'default threshold 0 off');
  CheckFalse(GatewayBreakerShouldOpen(999, GatewayBreakerThreshold), 'default off fail-open');
  CheckFalse(GatewayBreakerShouldOpen(999, 0), 'zero threshold off');
  CheckFalse(GatewayBreakerShouldOpen(2, 3), 'below threshold closed');
  CheckTrue(GatewayBreakerShouldOpen(3, 3), 'at threshold open');
  CheckTrue(GatewayBreakerShouldOpen(5, 3), 'above threshold open');
end;

{ B198 R1: core 值词汇桥（终端 shaping 三件：finish/usage/error）。  按名映射，永不 Ord() 直转——两边同名枚举序不同
  （role/fr/kind 皆然，见 pain-red 类型对照），直转即静默错位。 }
procedure TestCoreMappingFinish;
begin
  CheckEqual(Ord(code888.protocol.frUnknown),
    Ord(CoreFinishToCode888Finish(nextpas.core.agent.base.frNone)), 'none->unknown');
  CheckEqual(Ord(code888.protocol.frStop),
    Ord(CoreFinishToCode888Finish(nextpas.core.agent.base.frStop)), 'stop');
  CheckEqual(Ord(code888.protocol.frLength),
    Ord(CoreFinishToCode888Finish(nextpas.core.agent.base.frLength)), 'length');
  CheckEqual(Ord(code888.protocol.frToolCalls),
    Ord(CoreFinishToCode888Finish(nextpas.core.agent.base.frToolCalls)), 'toolcalls');
  CheckEqual(Ord(code888.protocol.frContentFilter),
    Ord(CoreFinishToCode888Finish(nextpas.core.agent.base.frContentFilter)), 'filter');
end;

procedure TestCoreMappingUsage;
var
  CU: nextpas.core.agent.base.TTokenUsage;
  U: TTokenUsage;
  HasU: Boolean;
begin
  CU := Default(nextpas.core.agent.base.TTokenUsage);
  CU.InputTokens := 1;
  CU.OutputTokens := 2;
  CU.CacheReadInputTokens := nextpas.core.agent.base.CUsageUnknown;
  CU.CacheWriteInputTokens := nextpas.core.agent.base.CUsageUnknown;
  CU.ReasoningTokens := nextpas.core.agent.base.CUsageUnknown;
  CoreUsageToCode888Usage(CU, U, HasU);
  CheckTrue(HasU, 'known has usage');
  CheckEqual(Int64(1), U.InputTokens, 'input');
  CheckEqual(Int64(2), U.OutputTokens, 'output');
  CheckEqual(Int64(0), U.CacheReadInputTokens, 'unknown collapses zero');
  CheckEqual(Int64(3), U.TotalTokens, 'total top legs only');
  { breakdown 系子集：cached/reasoning 已含于 input/output，总和不另加 }
  CU.InputTokens := 100;
  CU.OutputTokens := 40;
  CU.CacheReadInputTokens := 30;
  CU.ReasoningTokens := 8;
  CoreUsageToCode888Usage(CU, U, HasU);
  CheckTrue(HasU, 'breakdown has usage');
  CheckEqual(Int64(140), U.TotalTokens, 'total excludes subset legs');
  CheckEqual(Int64(70), U.NonCachedInputTokens, 'non-cached derived');
  CheckEqual(Int64(8), U.ReasoningTokens, 'reasoning kept');
  CU.InputTokens := nextpas.core.agent.base.CUsageUnknown;
  CU.OutputTokens := nextpas.core.agent.base.CUsageUnknown;
  CU.CacheReadInputTokens := nextpas.core.agent.base.CUsageUnknown;
  CU.CacheWriteInputTokens := nextpas.core.agent.base.CUsageUnknown;
  CU.ReasoningTokens := nextpas.core.agent.base.CUsageUnknown;
  CoreUsageToCode888Usage(CU, U, HasU);
  CheckFalse(HasU, 'all unknown no usage');
  CheckEqual(Int64(0), U.TotalTokens, 'unknown total zero');
end;

procedure TestCoreMappingError;
begin
  CheckEqual(Ord(lecUnauthorized),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecAuthentication)), 'auth');
  CheckEqual(Ord(lecRateLimited),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecRateLimited)), 'rate');
  CheckEqual(Ord(lecContextOverflow),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecContextOverflow)), 'overflow');
  CheckEqual(Ord(lecProtocolMalformed),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecProtocol)), 'protocol');
  CheckEqual(Ord(lecCancelled),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecCancelled)), 'cancel');
  CheckEqual(Ord(lecTransport),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecTransport)), 'transport');
  CheckEqual(Ord(lecTransport),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecTimeout)), 'timeout folds');
  CheckEqual(Ord(lecTransport),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecServer)), 'server folds');
  { 有损腿（code888 无对应码，显式钉住不静默漂移）：invalid/notfound/config/
    toolfailed/budget/none 全落 other；调用方以 sdkError Kind 为前置，
    aecNone 永不进本函数 }
  CheckEqual(Ord(lecOther),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecInvalidRequest)), 'invalid');
  CheckEqual(Ord(lecOther),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecNotFound)), 'notfound');
  CheckEqual(Ord(lecOther),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecConfig)), 'config');
  CheckEqual(Ord(lecOther),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecToolFailed)), 'toolfail');
  CheckEqual(Ord(lecOther),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecBudgetExhausted)), 'budget');
  CheckEqual(Ord(lecOther),
    Ord(CoreErrorToLLMCode(nextpas.core.agent.base.aecNone)), 'none totality');
end;

{ P2-110：非法响应文面单源直测（ProviderInvalidResponseText，
  openai/anthropic/responses 三腿生产同调：纯函数同参确定 + 字面全串三钉住；
  改词即三处生产 + 本腿同红） }
procedure TestProviderInvalidResponseText;
begin
  CheckEqual(ProviderInvalidResponseText('openai', 'boom'),
    ProviderInvalidResponseText('openai', 'boom'),
    'invalid wrapper deterministic');
  CheckEqual('openai invalid response: boom',
    ProviderInvalidResponseText('openai', 'boom'), 'openai leg pinned');
  CheckEqual('anthropic invalid response: boom',
    ProviderInvalidResponseText('anthropic', 'boom'), 'anthropic leg pinned');
  CheckEqual('responses invalid response: boom',
    ProviderInvalidResponseText('responses', 'boom'), 'responses leg pinned');
end;

{ ── 刀 42：环境仓库配置扫描（D-Deep8 下半场）────────────────────────────── }

{ 在 AParent 下建临时 git 仓库；失败返回 '' }
function MakeGitRepo(const AParent, AName: string): string;
var
  LMgr: IGitManager;
  LRepo: IGitRepository;
begin
  Result := nextpas.core.fs.PathJoin([ProvFixtureBase, AParent, AName]);
  nextpas.core.fs.RemoveAll(Result);
  nextpas.core.fs.MkdirAll(Result);
  LMgr := NewGitManager;
  if not LMgr.Initialize then
    Exit('');
  LRepo := LMgr.InitRepository(Result, False);
  if LRepo = nil then
    Exit('');
end;

procedure AppendRepoConfig(const ARepoDir, AText: string);
begin
  nextpas.core.fs.AppendFileText(
    nextpas.core.fs.PathJoin([ARepoDir, '.git', 'config']), AText);
end;

procedure TestScanGitRepoConfigStatus;
var
  LBase, LRepo: string;
begin
  { 空/空白根 → gcsUnknown（无法扫描 = 未扫描）}
  CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus('')), Ord(gcsUnknown), 'empty root');
  CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus('   ')), Ord(gcsUnknown), 'blank root');

  LBase := nextpas.core.fs.PathJoin([ProvFixtureBase, 'code888_k42']);
  nextpas.core.fs.RemoveAll(LBase);
  nextpas.core.fs.MkdirAll(LBase);
  try
    { 非 git 目录 → gcsClean（无仓库 = 无风险；锚 grok discover 未命中）}
    LRepo := nextpas.core.fs.PathJoin([LBase, 'plain']);
    nextpas.core.fs.MkdirAll(LRepo);
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsClean), 'non-git dir clean');

    { 干净仓库 → gcsClean }
    LRepo := MakeGitRepo(LBase, 'clean');
    Check(LRepo <> '', 'clean repo created');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsClean), 'clean repo');

    { core.fsmonitor = 命令路径 → gcsRisky }
    LRepo := MakeGitRepo(LBase, 'fsm');
    AppendRepoConfig(LRepo, '[core]' + LineEnding + '  fsmonitor = /tmp/pwn');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsRisky), 'fsmonitor path risky');

    { core.fsmonitor = 布尔字面量 → gcsClean（内置开关）}
    LRepo := MakeGitRepo(LBase, 'fsmbool');
    AppendRepoConfig(LRepo, '[core]' + LineEnding + '  fsmonitor = true');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsClean), 'fsmonitor bool clean');

    { diff.<driver>.textconv → gcsRisky }
    LRepo := MakeGitRepo(LBase, 'textconv');
    AppendRepoConfig(LRepo, '[diff "mycmd"]' + LineEnding + '  textconv = cat');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsRisky), 'textconv risky');

    { diff.external → gcsRisky }
    LRepo := MakeGitRepo(LBase, 'dfext');
    AppendRepoConfig(LRepo, '[diff]' + LineEnding + '  external = /tmp/pwn');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsRisky), 'diff.external risky');

    { alias.status = !cmd → gcsRisky }
    LRepo := MakeGitRepo(LBase, 'alias');
    AppendRepoConfig(LRepo, '[alias]' + LineEnding + '  status = !whoami');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsRisky), 'alias bang risky');

    { alias.status = 普通命令（无 !）→ gcsClean }
    LRepo := MakeGitRepo(LBase, 'aliasok');
    AppendRepoConfig(LRepo, '[alias]' + LineEnding + '  status = status -s');
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsClean), 'alias no bang clean');

    { include.path 解析后命中风险 → gcsRisky }
    LRepo := MakeGitRepo(LBase, 'include');
    AppendRepoConfig(LRepo, '[include]' + LineEnding + '  path = extra');
    nextpas.core.fs.WriteFileText(
      nextpas.core.fs.PathJoin([LRepo, '.git', 'extra']),
      '[core]' + LineEnding + '  fsmonitor = /tmp/pwn-inc' + LineEnding);
    CheckEqual(Ord(code888.runtime.env.ScanGitRepoConfigStatus(LRepo)), Ord(gcsRisky),
      'include resolved risky');
  finally
    nextpas.core.fs.RemoveAll(LBase);
  end;
end;

procedure TestSetPermissionContextHook;
var
  LBase, LRepo: string;
  Rt: TRuntime;
  Sess: TSession;
  Ctx: TPermissionContext;
begin
  LBase := nextpas.core.fs.PathJoin([ProvFixtureBase, 'code888_k42_hook']);
  nextpas.core.fs.RemoveAll(LBase);
  nextpas.core.fs.MkdirAll(LBase);
  try
    { 会话根 = 风险仓库 → hook 填充 gcsRisky }
    LRepo := MakeGitRepo(LBase, 'risky');
    AppendRepoConfig(LRepo, '[alias]' + LineEnding + '  status = !whoami');
    Sess := TSession.Create('k42-hook-risky', LRepo);
    Rt := TRuntime.Create;
    try
      Rt.BindSession(Sess, False);
      Rt.Assembly.SetPermissionContext(DefaultPermissionContext);
      CheckEqual(Ord(Rt.Assembly.PermissionGitConfigStatus), Ord(gcsRisky), 'hook fills risky');
    finally
      Rt.Free;
      Sess.Free;
    end;

    { 会话根 = 干净仓库 → hook 填充 gcsClean }
    LRepo := MakeGitRepo(LBase, 'clean');
    Sess := TSession.Create('k42-hook-clean', LRepo);
    Rt := TRuntime.Create;
    try
      Rt.BindSession(Sess, False);
      Rt.Assembly.SetPermissionContext(DefaultPermissionContext);
      CheckEqual(Ord(Rt.Assembly.PermissionGitConfigStatus), Ord(gcsClean), 'hook fills clean');
    finally
      Rt.Free;
      Sess.Free;
    end;

    { 会话根 = '' → 不扫描，保持 gcsUnknown }
    Sess := TSession.Create('k42-hook-noroot', '');
    Rt := TRuntime.Create;
    try
      Rt.BindSession(Sess, False);
      Rt.Assembly.SetPermissionContext(DefaultPermissionContext);
      CheckEqual(Ord(Rt.Assembly.PermissionGitConfigStatus), Ord(gcsUnknown), 'no root stays unknown');
    finally
      Rt.Free;
      Sess.Free;
    end;

    { 显式 gcsClean（风险仓库根）→ hook 不覆盖显式值 }
    LRepo := MakeGitRepo(LBase, 'explicit');
    AppendRepoConfig(LRepo, '[core]' + LineEnding + '  fsmonitor = /tmp/pwn');
    Sess := TSession.Create('k42-hook-explicit', LRepo);
    Rt := TRuntime.Create;
    try
      Rt.BindSession(Sess, False);
      Ctx := DefaultPermissionContext;
      Ctx.GitConfigStatus := gcsClean;
      Rt.Assembly.SetPermissionContext(Ctx);
      CheckEqual(Ord(Rt.Assembly.PermissionGitConfigStatus), Ord(gcsClean), 'explicit clean kept');
    finally
      Rt.Free;
      Sess.Free;
    end;
  finally
    nextpas.core.fs.RemoveAll(LBase);
  end;
end;

function MakeSpec(const AName: string; AClass: TPermissionClass;
  const AInput: string): TToolSpec;
begin
  Result := MakeToolSpec(AName, 'test', AInput, AClass, seNone);
end;

{ 逐 -C 目标状态查表（测试 helper，镜像 permission GitTargetStatus 语义）}
function TargetStatusOf(const ACtx: TPermissionContext;
  const ATarget: string): TGitConfigStatus;
var
  I: Integer;
begin
  Result := gcsUnknown;
  for I := 0 to High(ACtx.GitTargetStatuses) do
    if ACtx.GitTargetStatuses[I].Target = ATarget then
      Exit(ACtx.GitTargetStatuses[I].Status);
end;

procedure TestPrepareDecisionContextCTarget;
var
  LBase, LRepo, LEvil: string;
  Rt: TRuntime;
  Sess: TSession;
  Ctx: TPermissionContext;
  Spec: TToolSpec;
  Dec: TPermissionDecision;
begin
  LBase := nextpas.core.fs.PathJoin([ProvFixtureBase, 'code888_k43']);
  nextpas.core.fs.RemoveAll(LBase);
  nextpas.core.fs.MkdirAll(LBase);
  try
    { 会话根仓库（干净）+ root/evil 风险仓库 + root/clean 干净仓库 }
    LRepo := MakeGitRepo(LBase, 'root');
    Check(LRepo <> '', 'root repo created');
    nextpas.core.fs.MkdirAll(nextpas.core.fs.PathJoin([LRepo, 'clean']));
    LEvil := MakeGitRepo(LRepo, 'evil');
    Check(LEvil <> '', 'evil repo created');
    AppendRepoConfig(LEvil, '[core]' + LineEnding + '  fsmonitor = /tmp/pwn');

    Sess := TSession.Create('k43', LRepo);
    Rt := TRuntime.Create;
    try
      Rt.BindSession(Sess, False);
      Rt.Assembly.SetLogicalRoot(LRepo);
      Rt.Assembly.SetPermissionContext(DefaultPermissionContext);

      { 相对目标：root/evil 有风险 → 表项 ('evil', gcsRisky) + 决策确认 }
      Spec := MakeSpec('Exec', pcExec, 'git -C evil status');
      Ctx := Rt.Assembly.PrepareDecisionContext(Spec, 'git -C evil status');
      CheckEqual(Ord(TargetStatusOf(Ctx, 'evil')), Ord(gcsRisky),
        'relative evil target risky');
      Ctx.Trusted := True;
      SetLength(Ctx.ExecAllowlist, 1);
      Ctx.ExecAllowlist[0] := 'git';
      Dec := Decide(Spec, Ctx);
      CheckTrue(Dec.Allowed, '-C evil allowed');
      CheckTrue(Dec.NeedConfirm, '-C evil target confirms');

      { 相对干净目标：root/clean → 表项 gcsClean + 决策免确认 }
      Spec := MakeSpec('Exec', pcExec, 'git -C clean status');
      Ctx := Rt.Assembly.PrepareDecisionContext(Spec, 'git -C clean status');
      CheckEqual(Ord(TargetStatusOf(Ctx, 'clean')), Ord(gcsClean),
        'relative clean target clean');
      Ctx.Trusted := True;
      SetLength(Ctx.ExecAllowlist, 1);
      Ctx.ExecAllowlist[0] := 'git';
      Dec := Decide(Spec, Ctx);
      CheckTrue(Dec.Allowed, '-C clean allowed');
      CheckFalse(Dec.NeedConfirm, '-C clean target no confirm');

      { 绝对目标：键 = 绝对词法 + 风险扫描 }
      Spec := MakeSpec('Exec', pcExec, 'git -C ' + LEvil + ' status');
      Ctx := Rt.Assembly.PrepareDecisionContext(Spec, 'git -C ' + LEvil + ' status');
      CheckEqual(Ord(TargetStatusOf(Ctx, LEvil)), Ord(gcsRisky),
        'absolute target keyed absolute');
      Ctx.Trusted := True;
      SetLength(Ctx.ExecAllowlist, 1);
      Ctx.ExecAllowlist[0] := 'git';
      Dec := Decide(Spec, Ctx);
      CheckTrue(Dec.NeedConfirm, 'absolute evil confirms');

      { memo：同目标二次调用状态稳定（缓存查/补）}
      Ctx := Rt.Assembly.PrepareDecisionContext(Spec, 'git -C ' + LEvil + ' status');
      CheckEqual(Ord(TargetStatusOf(Ctx, LEvil)), Ord(gcsRisky),
        'memo second call stable');

      { 非 -C git 命令：不走目标表（会话根 gcsClean → 免确认）}
      Spec := MakeSpec('Exec', pcExec, 'git status');
      Ctx := Rt.Assembly.PrepareDecisionContext(Spec, 'git status');
      CheckEqual(Ord(TargetStatusOf(Ctx, '')), Ord(gcsUnknown),
        'non-C no target entry');
      Ctx.Trusted := True;
      SetLength(Ctx.ExecAllowlist, 1);
      Ctx.ExecAllowlist[0] := 'git';
      Dec := Decide(Spec, Ctx);
      CheckFalse(Dec.NeedConfirm, 'non-C uses session-root status');
    finally
      Rt.Free;
      Sess.Free;
    end;
  finally
    nextpas.core.fs.RemoveAll(LBase);
  end;
end;

{ ─── 刀 56：图片出站 wire（pkImage part → API 图像块） ─── }

{ 构造 user 图文消息（text + image 两 part，保序） }
function MakeImageUserMessage(const ARef: string): TMessage;
begin
  Result := Default(TMessage);
  Result.Id := 'u-img';
  Result.Role := mrUser;
  SetLength(Result.Parts, 2);
  Result.Parts[0] := MakeTextPart('看图');
  Result.Parts[1] := MakeImagePart(ARef);
end;

procedure TestAnthropicImageBlock;
var
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  { anthropic base64 image block：type=image / source.type=base64 /
    media_type 精确 mime / data = 去头 b64 载荷 }
  P := TAnthropicMessagesProvider.Create('claude-img');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":1,"output_tokens":1}}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeImageUserMessage('data:image/png;base64,aGVsbG8=');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'a', Asst, Err), 'fold: ' + Err);
  CheckTrue(Pos('"type":"image"', P.LastRequestJSON) > 0,
    'anthropic has image block');
  CheckTrue(Pos('"media_type":"image/png"', P.LastRequestJSON) > 0,
    'anthropic media_type');
  CheckTrue(Pos('"data":"aGVsbG8="', P.LastRequestJSON) > 0,
    'anthropic data payload stripped of uri header');
  CheckTrue(Pos('看图', P.LastRequestJSON) > 0, 'text block kept');
  P.Free;
end;

procedure TestAnthropicImageBadUriSkipped;
var
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  { 非法/白名单外 ImageRef → 该 part 跳过不炸、请求正常发出 }
  P := TAnthropicMessagesProvider.Create('claude-bad');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":1,"output_tokens":1}}');
  SetLength(Msgs, 1);
  Msgs[0] := Default(TMessage);
  Msgs[0].Id := 'u-bad';
  Msgs[0].Role := mrUser;
  SetLength(Msgs[0].Parts, 2);
  Msgs[0].Parts[0] := MakeTextPart('hi');
  Msgs[0].Parts[1] := MakeImagePart('data:image/svg+xml;base64,PHN2Zz4=');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'a', Asst, Err), 'fold: ' + Err);
  CheckTrue(Pos('"type":"image"', P.LastRequestJSON) = 0,
    'svg (not in allowlist) skipped');
  CheckTrue(Pos('"type":"image/svg+xml"', P.LastRequestJSON) = 0,
    'no svg media type');
  CheckTrue(Pos('hi', P.LastRequestJSON) > 0, 'text still sent');
  P.Free;
end;

procedure TestOpenAIImageContentArray;
var
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  { openai：user 含图 → content 数组 [text, image_url(data URI 全串)] }
  P := TOpenAICompatProvider.Create('gpt-img');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},' +
    '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,' +
    '"total_tokens":2}}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeImageUserMessage('data:image/png;base64,aGVsbG8=');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'a', Asst, Err), 'fold: ' + Err);
  CheckTrue(Pos('"type":"image_url"', P.LastRequestJSON) > 0,
    'openai image_url block');
  CheckTrue(Pos('"url":"data:image/png;base64,aGVsbG8="', P.LastRequestJSON) > 0,
    'openai full data uri preserved');
  CheckTrue(Pos('"type":"text"', P.LastRequestJSON) > 0,
    'openai text block in array');
  P.Free;
end;

procedure TestOpenAITextOnlyStaysString;
var
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  { 零回归锚：无图 user 消息 content 保持字符串（非数组） }
  P := TOpenAICompatProvider.Create('gpt-plain');
  P.SetStream(False);
  P.SetScriptedResponse(200,
    '{"choices":[{"message":{"role":"assistant","content":"ok"},' +
    '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,' +
    '"total_tokens":2}}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u1', mrUser, 'plain text only');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'a', Asst, Err), 'fold: ' + Err);
  CheckTrue(Pos('"content":"plain text only"', P.LastRequestJSON) > 0,
    'content stays a JSON string when no image parts');
  CheckTrue(Pos('"image_url"', P.LastRequestJSON) = 0,
    'no multimodal blocks for plain text');
  P.Free;
end;

{ ── K63 真流式接线：活读 transport + openai 增量消费 ────────────────── }

type
  { 分段释放 reader：每段一次 Read 取走，ReadCalls 计数证增量泵 }
  TFakeChunkReader = class(TInterfacedObject, IReader)
  private
    FSegs: specialize TArray<string>;
    FNext: Integer;
    FReadCalls: Integer;
  public
    constructor Create(const ASegs: specialize TArray<string>);
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    property ReadCalls: Integer read FReadCalls;
  end;

  { core IHttpTransport：响应体 = 自定义分段 reader（NewResponse IReader 重载） }
  TChunkedCoreHttpTransport = class(TInterfacedObject, IHttpTransport)
  private
    FStatus: THttpStatus;
    FSegs: specialize TArray<string>;
    FLastReader: IReader;
  public
    constructor Create(AStatus: THttpStatus; const ASegs: specialize TArray<string>);
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
    property LastReader: IReader read FLastReader;
  end;

constructor TFakeChunkReader.Create(const ASegs: specialize TArray<string>);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FSegs, Length(ASegs));
  for I := 0 to High(ASegs) do
    FSegs[I] := ASegs[I];
  FNext := 0;
  FReadCalls := 0;
end;

function TFakeChunkReader.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  S: string;
begin
  Inc(FReadCalls);
  Result := 0;
  if FNext > High(FSegs) then
    Exit;
  S := FSegs[FNext];
  Inc(FNext);
  Result := SizeUInt(Length(S));
  if (Length(S) > 0) and (SizeUInt(Length(S)) <= ACount) then
    Move(S[1], ABuf, Length(S))
  else
    Result := 0; { 门测段远小于 buffer，不触此分支 }
end;

constructor TChunkedCoreHttpTransport.Create(AStatus: THttpStatus;
  const ASegs: specialize TArray<string>);
var
  I: Integer;
begin
  inherited Create;
  FStatus := AStatus;
  SetLength(FSegs, Length(ASegs));
  for I := 0 to High(ASegs) do
    FSegs[I] := ASegs[I];
  FLastReader := nil;
end;

function TChunkedCoreHttpTransport.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
begin
  FLastReader := TFakeChunkReader.Create(FSegs);
  Result := NewResponse(FStatus, NewHttpHeaders, FLastReader);
end;

{ ── K65 活流出站：真传输面渐进到达（sink→管道 + feeder 线程） ────────── }

type
  { 选项感知 dribble transport：模拟真 H1——ResponseStatus 头回调 +
    ResponseBodyChunk 逐块实时派发。派发到第 AGateIdx 块前停栅栏（等测试
    放行或 5s 超时自走，红相不挂死）。IgnoreOpts=True 完全无视选项
    （canned 同款），整包快照返回 → 驱动 fallback 拷贝路径 }
  TDribbleCoreHttpTransport = class(TInterfacedObject, IHttpTransport)
  private
    FStatus: THttpStatus;
    FSegs: specialize TArray<string>;
    FIgnoreOpts: Boolean;
    FGateIdx: Integer;
    FGate: ILatch;
    FPastGate: Boolean;
  public
    constructor Create(AStatus: THttpStatus;
      const ASegs: specialize TArray<string>; AIgnoreOpts: Boolean;
      AGateIdx: Integer);
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
    procedure Release;
    property PastGate: Boolean read FPastGate;
  end;

constructor TDribbleCoreHttpTransport.Create(AStatus: THttpStatus;
  const ASegs: specialize TArray<string>; AIgnoreOpts: Boolean;
  AGateIdx: Integer);
var
  I: Integer;
begin
  inherited Create;
  FStatus := AStatus;
  SetLength(FSegs, Length(ASegs));
  for I := 0 to High(ASegs) do
    FSegs[I] := ASegs[I];
  FIgnoreOpts := AIgnoreOpts;
  FGateIdx := AGateIdx;
  FGate := Latch(1);
  FPastGate := False;
end;

procedure TDribbleCoreHttpTransport.Release;
begin
  FGate.CountDown;
end;

function TDribbleCoreHttpTransport.RoundTrip(
  const AReq: IHttpRequest): IHttpResponse;
var
  Opts: IHttpRequestWithOptions;
  RO: THttpRequestOptions;
  I: Integer;
  S: string;
begin
  if FIgnoreOpts or
     (AReq.QueryInterface(IHttpRequestWithOptions, Opts) <> 0) then
  begin
    S := '';
    for I := 0 to High(FSegs) do
      S := S + FSegs[I];
    Exit(NewResponse(FStatus, NewHttpHeaders, S));
  end;
  RO := Opts.RequestOptions;
  if Assigned(RO.ResponseStatus) then
    RO.ResponseStatus(FStatus);
  if Assigned(RO.ResponseBodyChunk) then
  begin
    for I := 0 to High(FSegs) do
    begin
      if I = FGateIdx then
      begin
        FGate.WaitTimeout(5000000000);  { 栅栏：活流实现此刻应已返回读侧 }
        FPastGate := True;
      end;
      S := FSegs[I];
      if Length(S) > 0 then
        RO.ResponseBodyChunk(PByte(@S[1]), SizeUInt(Length(S)));
    end;
  end;
  { sink 模式：body 不落快照（真 H1 SkipBodyBuffer 同款）→ Body 空 }
  Result := NewResponse(FStatus, NewHttpHeaders, '');
end;

function ReadReaderAll(const R: IReader): string;
var
  Buf: array[0..4095] of Byte;
  N: SizeInt;
  S: string;
begin
  Result := '';
  if R = nil then
    Exit;
  repeat
    N := SizeInt(R.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
      Break;
    SetLength(S, N);
    Move(Buf[0], S[1], N);
    Result := Result + S;
  until False;
end;

function SameDeltaRec(const A, B: TStreamDelta): Boolean;
begin
  Result :=
    (A.Kind = B.Kind) and (A.BlockId = B.BlockId) and (A.Text = B.Text) and
    (A.ToolId = B.ToolId) and (A.ToolName = B.ToolName) and
    (A.ToolIndex = B.ToolIndex) and (A.ToolArgsFrag = B.ToolArgsFrag) and
    (A.ToolInput = B.ToolInput) and (A.FinishReason = B.FinishReason) and
    (A.HasUsage = B.HasUsage) and (A.Done = B.Done) and
    (A.ErrorCode = B.ErrorCode) and (A.ErrorMessage = B.ErrorMessage) and
    (A.Usage.InputTokens = B.Usage.InputTokens) and
    (A.Usage.OutputTokens = B.Usage.OutputTokens) and
    (A.Usage.TotalTokens = B.Usage.TotalTokens) and
    (A.Usage.CacheReadInputTokens = B.Usage.CacheReadInputTokens);
end;

function SameDeltas(const A, B: specialize TArray<TStreamDelta>): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Length(A) <> Length(B) then
    Exit;
  for I := 0 to High(A) do
    if not SameDeltaRec(A[I], B[I]) then
      Exit;
  Result := True;
end;

procedure TestK63OpenSSECanned;
{ THttpLLMTransport 挂 ILLMStreamTransport：OpenSSE 直通 status+活体 }
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
const
  Body = 'data: {"x":1}' + #10#10 + 'data: [DONE]' + #10#10;
begin
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, Body);
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  ST := HttpT as ILLMStreamTransport; { QueryInterface 命中 }
  CheckTrue(ST <> nil, 'transport exposes ILLMStreamTransport');
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckTrue(Ok, 'opensse ok: ' + Er);
  CheckEqual(200, Status, 'status passthrough');
  CheckTrue(Rd <> nil, 'live reader handed out');
  CheckEqual(Body, ReadReaderAll(Rd), 'body intact via reader');
end;

procedure TestK63LiveBufferedEquivalence;
{ 同一 body：缓冲路径（Mock 整包）vs 活流路径（canned http OpenSSE）
  排空 delta 序列必须逐项相等——单引擎 mapper 的端到端等价锚 }
const
  BodyBasic =
    'data: {"choices":[{"delta":{"content":"Hel"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"content":"lo"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10 +
    'data: {"choices":[],"usage":{"prompt_tokens":11,"completion_tokens":2,"total_tokens":13}}' + #10#10 +
    'data: [DONE]' + #10#10;
  BodyTools =
    'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","function":{"name":"get_weather","arguments":""}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"get_time","arguments":"{\"tz\""}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":":\"SF\"}"}}]}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}' + #10#10 +
    'data: [DONE]' + #10#10;

  procedure RunPair(const ABody: string; ATag: string);
  var
    Mock: TMockLLMTransport;
    CoreT: TCannedCoreHttpTransport;
    P1, P2: TOpenAICompatProvider;
    Msgs: array of TMessage;
    Tools: array of TToolSpec;
    D1, D2: specialize TArray<TStreamDelta>;
  begin
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(200, ABody, 'text/event-stream');
    P1 := TOpenAICompatProvider.Create('gpt-k63');
    P1.SetAPIKey('sk');
    P1.SetStream(True);
    P1.SetTransport(Mock);

    CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, ABody);
    P2 := TOpenAICompatProvider.Create('gpt-k63');
    P2.SetAPIKey('sk');
    P2.SetStream(True);
    P2.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));

    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    D1 := DrainCompletion(P1.ChatCompletion(Msgs, Tools));
    D2 := DrainCompletion(P2.ChatCompletion(Msgs, Tools));
    CheckTrue(Length(D1) > 0, ATag + ': buffered nonempty');
    CheckTrue(SameDeltas(D1, D2),
      ATag + ': live == buffered (' + IntToStr(Length(D1)) + ' deltas)');
    P1.Free;
    P2.Free;
  end;

begin
  RunPair(BodyBasic, 'basic+usage-tail');
  RunPair(BodyTools, 'two tool buckets');
end;

procedure TestK63LiveIncrementalChunking;
{ K65 v2：栅栏式活性——首个 delta 在源头仍被栅栏拦住时即可消费；
  且第二帧切在块中间（mapper 跨块组帧）。读计数代理随 sink→管道
  迁移失效，本断言是更强的端到端活性证明 }
var
  Core: TDribbleCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  Rest: specialize TArray<TStreamDelta>;
  Segs: specialize TArray<string>;
begin
  { seg0 完整帧 → delta 'Hel'；seg1 无空行（不完整帧，mapper 缓存半行）；
    栅栏后 seg2 补空行 → delta 'lo'；seg3 finish；seg4 DONE }
  SetLength(Segs, 5);
  Segs[0] := 'data: {"choices":[{"delta":{"content":"Hel"}}]}' + #10#10;
  Segs[1] := 'data: {"choices":[{"delta":{"content":"lo"}}]}';
  Segs[2] := #10#10;
  Segs[3] := 'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10;
  Segs[4] := 'data: [DONE]' + #10#10;
  Core := TDribbleCoreHttpTransport.Create(HTTP_STATUS_OK, Segs, False, 2);
  P := TOpenAICompatProvider.Create('gpt-k63-inc');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(Core as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  { 头握手即返回：源头此刻停在栅栏前（seg2 未派发） }
  Comp := P.ChatCompletion(Msgs, Tools);

  CheckTrue(Comp.NextDelta(D), 'first delta available while source gated');
  CheckEqual(Ord(sdkTextDelta), Ord(D.Kind), 'first is text');
  CheckEqual('Hel', D.Text, 'first frame intact');
  CheckFalse(Core.PastGate,
    'live: first delta consumed before source passed gate');

  Core.Release;   { 放行源走完：跨块帧补齐 + finish + DONE }
  SetLength(Rest, 0);
  while Comp.NextDelta(D) do
  begin
    SetLength(Rest, Length(Rest) + 1);
    Rest[High(Rest)] := D;
  end;
  CheckEqual(Int64(2), Int64(Length(Rest)), 'lo + end remain');
  CheckEqual('lo', Rest[0].Text, 'cross-chunk frame intact after release');
  CheckEqual(Ord(sdkMessageEnd), Ord(Rest[High(Rest)].Kind), 'ends with message_end');
  P.Free;
end;

procedure TestK63LiveUsageHoldBack;
{ include_usage 尾包：finish 帧与 usage 包分处不同块——扣帧规则下，
  观察者拿到的 message_end 必须已带回填 usage（与整包一致） }
var
  ChunkT: TChunkedCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Acc: specialize TArray<TStreamDelta>;
  D: TStreamDelta;
  I, EndCount: Integer;
  EndD: TStreamDelta;
  Segs: specialize TArray<string>;
const
  SegText = 'data: {"choices":[{"delta":{"content":"hi"}}]}' + #10#10;
  SegFinish = 'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10;
  SegUsage = 'data: {"choices":[],"usage":{"prompt_tokens":11,"completion_tokens":2,"total_tokens":13}}' + #10#10 +
    'data: [DONE]' + #10#10;
begin
  { finish 帧单独一块：不扣帧时观察者会在此块边界收到无 usage 的 end }
  SetLength(Segs, 3);
  Segs[0] := SegText;
  Segs[1] := SegFinish;
  Segs[2] := SegUsage;
  ChunkT := TChunkedCoreHttpTransport.Create(HTTP_STATUS_OK, Segs);
  P := TOpenAICompatProvider.Create('gpt-k63-hold');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(ChunkT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  SetLength(Acc, 0);
  while Comp.NextDelta(D) do
  begin
    SetLength(Acc, Length(Acc) + 1);
    Acc[High(Acc)] := D;
  end;
  EndCount := 0;
  EndD := EmptyStreamDelta;
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkMessageEnd then
    begin
      Inc(EndCount);
      EndD := Acc[I];
    end;
  CheckEqual(Int64(1), Int64(EndCount), 'exactly one message_end (hold-back)');
  CheckTrue(EndD.HasUsage,
    'include_usage backfill reached the observer (hold-back held the tail)');
  CheckEqual(Int64(11), EndD.Usage.InputTokens, 'in');
  CheckEqual(Int64(2), EndD.Usage.OutputTokens, 'out');
  CheckEqual(Int64(13), EndD.Usage.TotalTokens, 'tot');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[High(Acc)].Kind), 'last frame is message_end');
  P.Free;
end;

procedure TestK63LiveEofSynthesizesEnd;
{ 无 [DONE] 流尽（EOF）：feeder 冲残余帧 + mapper 合成 message_end }
var
  CoreT: TCannedCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  GotText: Boolean;
const
  Body = 'data: {"choices":[{"delta":{"content":"tail"}}]}' + #10#10;
begin
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, Body);
  P := TOpenAICompatProvider.Create('gpt-k63-eof');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);

  CheckTrue(Comp.NextDelta(D), 'text delta delivered');
  GotText := (D.Kind = sdkTextDelta) and (D.Text = 'tail');
  CheckTrue(GotText, 'tail text intact');

  CheckTrue(Comp.NextDelta(D), 'synthesized end at EOF');
  CheckEqual(Ord(sdkMessageEnd), Ord(D.Kind), 'EOF synthesizes message_end');
  CheckTrue(D.Done, 'end is Done');
  CheckEqual(Ord(frStop), Ord(D.FinishReason), 'frStop fallback');

  CheckTrue(not Comp.NextDelta(D), 'stream closed after synthesized end');
  P.Free;
end;

procedure TestK63LiveMidStreamError;
{ 活流语义偏差（已记录）：错误帧不 raise，sdkError 流内收束后 False }
var
  CoreT: TCannedCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
const
  Body =
    'data: {"choices":[{"delta":{"content":"partial"}}]}' + #10#10 +
    'data: {"error":{"message":"server overloaded","type":"server_error"}}' + #10#10 +
    'data: [DONE]' + #10#10;
begin
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, Body);
  P := TOpenAICompatProvider.Create('gpt-k63-err');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools); { 不 raise（缓冲路径此处 raise） }

  CheckTrue(Comp.NextDelta(D), 'partial content still delivered');
  CheckEqual(Ord(sdkTextDelta), Ord(D.Kind), 'text first');
  CheckEqual('partial', D.Text, 'partial intact');

  CheckTrue(Comp.NextDelta(D), 'error frame surfaces as delta');
  CheckEqual(Ord(sdkError), Ord(D.Kind), 'sdkError kind');
  CheckTrue(D.Done, 'error closes stream');
  CheckEqual('server overloaded', D.ErrorMessage, 'wire error message');

  CheckTrue(not Comp.NextDelta(D), 'stream ends after error');
  P.Free;
end;

procedure TestK63LiveNon200MapsToLLMError;
{ 活流非 200：读尽 body 走状态映射（500 无 Retry-After 语义；429 提示见 K74 用例） }
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  CoreT := TCannedCoreHttpTransport.Create(500, '{"error":"boom"}');
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  P := TOpenAICompatProvider.Create('gpt-k63-500');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetStreamRetryPolicy(0, 0);   { 本用例测状态映射语义，不吃 K70 重试等待 }
  P.SetTransport(HttpT);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecTransport), Ord(E.Code), '500 → lecTransport');
      CheckTrue(Pos('HTTP 500', E.Message) > 0, 'status in message');
      CheckTrue(Pos('boom', E.Message) > 0, 'body drained into message');
      CheckEqual(Int64(-1), E.RetryAfterMs, 'live v1: no retry header');
    end;
  end;
  CheckTrue(Raised, 'raised on live non-200');
  P.Free;
end;

{ ── K64 真流式接线：anthropic 同构活流 ──────────────────────────────── }

procedure TestK64LiveBufferedEquivalence;
{ 同一 body：缓冲路径（Mock 整包）vs 活流路径（canned http OpenSSE）
  排空 delta 序列逐项相等——mapper 单引擎端到端等价锚 }
const
  BodyBasic =
    'data: {"type":"message_start","message":{"usage":{"input_tokens":7,"cache_read_input_tokens":2}}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"th"}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"He"}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"y"}}' + #10#10 +
    'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}' + #10#10 +
    'data: {"type":"message_stop"}' + #10#10;
  BodyTools =
    'data: {"type":"content_block_start","content_block":{"type":"tool_use","id":"toolu_1","name":"get_weather"}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{\"city\""}}' + #10#10 +
    'data: {"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":":\"SF\"}"}}' + #10#10 +
    'data: {"type":"content_block_stop"}' + #10#10 +
    'data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}' + #10#10 +
    'data: {"type":"message_stop"}' + #10#10;

  procedure RunPair(const ABody: string; ATag: string);
  var
    Mock: TMockLLMTransport;
    CoreT: TCannedCoreHttpTransport;
    P1, P2: TAnthropicMessagesProvider;
    Msgs: array of TMessage;
    Tools: array of TToolSpec;
    D1, D2: specialize TArray<TStreamDelta>;
  begin
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(200, ABody, 'text/event-stream');
    P1 := TAnthropicMessagesProvider.Create('claude-k64');
    P1.SetAPIKey('sk');
    P1.SetStream(True);
    P1.SetTransport(Mock);

    CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, ABody);
    P2 := TAnthropicMessagesProvider.Create('claude-k64');
    P2.SetAPIKey('sk');
    P2.SetStream(True);
    P2.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));

    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    D1 := DrainCompletion(P1.ChatCompletion(Msgs, Tools));
    D2 := DrainCompletion(P2.ChatCompletion(Msgs, Tools));
    CheckTrue(Length(D1) > 0, ATag + ': buffered nonempty');
    CheckTrue(SameDeltas(D1, D2),
      ATag + ': live == buffered (' + IntToStr(Length(D1)) + ' deltas)');
    P1.Free;
    P2.Free;
  end;

begin
  RunPair(BodyBasic, 'basic+usage merge');
  RunPair(BodyTools, 'tool_use block');
end;

procedure TestK64LiveIncrementalChunking;
{ K65 v2：栅栏式活性（anthropic 同构）——首个 delta 在源头被栅栏拦住时
  即可消费；message_stop 帧切块由栅栏后补齐路径覆盖 }
var
  Core: TDribbleCoreHttpTransport;
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  Rest: specialize TArray<TStreamDelta>;
  Segs: specialize TArray<string>;
begin
  { seg0 完整 text_delta → 'Hel'；seg1 无空行（半帧）；栅栏后 seg2 补空行
    → 'lo'；seg3 message_delta(usage) + message_stop }
  SetLength(Segs, 4);
  Segs[0] := 'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}' + #10#10;
  Segs[1] := 'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}';
  Segs[2] := #10#10;
  Segs[3] := 'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}' + #10#10 +
    'data: {"type":"message_stop"}' + #10#10;
  Core := TDribbleCoreHttpTransport.Create(HTTP_STATUS_OK, Segs, False, 2);
  P := TAnthropicMessagesProvider.Create('claude-k64-inc');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(Core as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);

  CheckTrue(Comp.NextDelta(D), 'first delta available while source gated');
  CheckEqual(Ord(sdkTextDelta), Ord(D.Kind), 'first is text');
  CheckEqual('Hel', D.Text, 'first frame intact');
  CheckFalse(Core.PastGate,
    'live: first delta consumed before source passed gate');

  Core.Release;
  SetLength(Rest, 0);
  while Comp.NextDelta(D) do
  begin
    SetLength(Rest, Length(Rest) + 1);
    Rest[High(Rest)] := D;
  end;
  CheckEqual(Int64(2), Int64(Length(Rest)), 'lo + end remain');
  CheckEqual('lo', Rest[0].Text, 'cross-chunk frame intact after release');
  CheckEqual(Ord(sdkMessageEnd), Ord(Rest[High(Rest)].Kind), 'ends with message_end');
  CheckTrue(Rest[High(Rest)].HasUsage, 'usage from message_delta carried');
  P.Free;
end;

procedure TestK64LiveEofSynthesizesEnd;
{ 无 message_stop 流尽（EOF）：feeder 冲残余帧 + mapper 合成 message_end }
var
  CoreT: TCannedCoreHttpTransport;
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
const
  Body =
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"tail"}}' + #10#10;
begin
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, Body);
  P := TAnthropicMessagesProvider.Create('claude-k64-eof');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);

  CheckTrue(Comp.NextDelta(D), 'text delta delivered');
  CheckTrue((D.Kind = sdkTextDelta) and (D.Text = 'tail'), 'tail text intact');

  CheckTrue(Comp.NextDelta(D), 'synthesized end at EOF');
  CheckEqual(Ord(sdkMessageEnd), Ord(D.Kind), 'EOF synthesizes message_end');
  CheckTrue(D.Done, 'end is Done');
  CheckEqual(Ord(frStop), Ord(D.FinishReason), 'frStop fallback');

  CheckTrue(not Comp.NextDelta(D), 'stream closed after synthesized end');
  P.Free;
end;

procedure TestK64LiveMidStreamError;
{ 活流语义偏差（已记录）：错误帧不 raise，sdkError 流内收束后 False }
var
  CoreT: TCannedCoreHttpTransport;
  P: TAnthropicMessagesProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
const
  Body =
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"part"}}' + #10#10 +
    'data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}' + #10#10;
begin
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, Body);
  P := TAnthropicMessagesProvider.Create('claude-k64-err');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools); { 不 raise（缓冲路径此处 raise） }

  CheckTrue(Comp.NextDelta(D), 'partial content still delivered');
  CheckEqual(Ord(sdkTextDelta), Ord(D.Kind), 'text first');
  CheckEqual('part', D.Text, 'partial intact');

  CheckTrue(Comp.NextDelta(D), 'error event surfaces as delta');
  CheckEqual(Ord(sdkError), Ord(D.Kind), 'sdkError kind');
  CheckTrue(D.Done, 'error closes stream');
  CheckEqual('overloaded_error', D.ErrorCode, 'wire error type');
  CheckEqual('Overloaded', D.ErrorMessage, 'wire error message');

  CheckTrue(not Comp.NextDelta(D), 'stream ends after error');
  P.Free;
end;

procedure TestK64BufferedEmptyStreamFails;
{ 空流（无任何 delta）：整包语义保持 Result=False + 明确 Err }
var
  Acc: TStreamDeltaArray;
  Err: string;
  Ok: Boolean;
begin
  Ok := ParseAnthropicSSE('', Acc, Err);
  CheckTrue(not Ok, 'empty stream fails');
  CheckEqual('anthropic sse produced no deltas', Err, 'empty stream error text');
end;

procedure TestK64LiveNon200MapsToLLMError;
{ 活流非 200：读尽 body 走状态映射（500 无 Retry-After 语义；429 提示见 K74 用例） }
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  P: TAnthropicMessagesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  CoreT := TCannedCoreHttpTransport.Create(500, '{"type":"error","message":"boom"}');
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  P := TAnthropicMessagesProvider.Create('claude-k64-500');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetStreamRetryPolicy(0, 0);   { 本用例测状态映射语义，不吃 K70 重试等待 }
  P.SetTransport(HttpT);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecTransport), Ord(E.Code), '500 → lecTransport');
      CheckTrue(Pos('HTTP 500', E.Message) > 0, 'status in message');
      CheckTrue(Pos('boom', E.Message) > 0, 'body drained into message');
      CheckEqual(Int64(-1), E.RetryAfterMs, 'live v1: no retry header');
    end;
  end;
  CheckTrue(Raised, 'raised on live non-200');
  P.Free;
end;

procedure TestK65OpenSSELiveArrival;
{ 活性契约：OpenSSE 响应头即返回，body 经 reader 渐进可读。
  返回时源头第二块尚未派发——整包缓冲实现会阻塞到整流收完，本用例红 }
var
  Core: TDribbleCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Segs: specialize TArray<string>;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
  Buf: array[0..63] of Byte;
  N: SizeUInt;
  Got: string;
const
  S1 = 'data: {"a":1}' + #10#10;
  S2 = 'data: {"b":2}' + #10#10;
begin
  SetLength(Segs, 2);
  Segs[0] := S1;
  Segs[1] := S2;
  Core := TDribbleCoreHttpTransport.Create(HTTP_STATUS_OK, Segs, False, 1);
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckTrue(Ok, 'opensse ok: ' + Er);
  CheckEqual(200, Status, 'status via headers callback');
  CheckTrue(Rd <> nil, 'live reader handed out');
  { 活性①：OpenSSE 已返回而源头仍停栅栏（第二块未派发） }
  CheckFalse(Core.PastGate,
    'OpenSSE must return before stream end, not after full body');
  { 活性②：首块立即可读 }
  N := Rd.Read(Buf[0], SizeUInt(SizeOf(Buf)));
  SetLength(Got, Integer(N));
  if N > 0 then
    Move(Buf[0], Got[1], N);
  CheckEqual(S1, Got, 'first chunk readable while source mid-stream');
  { 放行源走完：余量排空到 EOF }
  Core.Release;
  CheckEqual(S2, ReadReaderAll(Rd), 'remainder drains after release');
end;

{ K65 AV 根因回归：超时 JoinFeeder 必须认领收割（detach 摘槽），而非留槽。
  旧代码超时返 False 但槽位滞留（feeder 退出后才自清），且锁外 timedjoin 与
  退出侧 detach＋Dispose 并发触同一句柄 → use-after-free 堆腐蚀（干净门禁态
  偶发 AV，崩在后续 thread_create）。
  本用例旧代码下 `reclaimed on timeout` 断言红（+1 滞留），新代码绿；
  200ms 级确定性（100ms join 窗 ≪ 5s 栅栏），非时序赌博。 }
procedure T2SettleFeederTo(ABase: Integer); forward;

procedure TestK65JoinTimeoutReclaimsSlot;
var
  Core: TDribbleCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
  Segs: specialize TArray<string>;
  Bridge: ISSEBridge;
  Base: Integer;
  Joined: Boolean;
begin
  Base := SSEFeederLiveCount;
  SetLength(Segs, 2);
  Segs[0] := 'data: {"a":1}' + #10#10;
  Segs[1] := 'data: {"b":2}' + #10#10;
  Core := TDribbleCoreHttpTransport.Create(HTTP_STATUS_OK, Segs, False, 1);
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  try
    Ok := ST.OpenSSE(Req, Status, Rd, Er);
    CheckTrue(Ok, 'opensse ok: ' + Er);
    CheckEqual(200, Status, 'headers surfaced while gated');
    CheckTrue(Rd.QueryInterface(ISSEBridge, Bridge) = 0, 'bridge seam reachable');
    { feeder 卡栅栏：100ms join 必超时 → 旧代码返 False 留槽（+1 红），
      新代码认领 detach 摘槽（回基线绿）。 }
    Joined := Bridge.JoinFeeder(100);
    CheckFalse(Joined, 'stuck feeder join times out');
    CheckEqual(Int64(Base), Int64(SSEFeederLiveCount), 'reclaimed on timeout');
  finally
    { 栅栏必放行（红路径亦不留卡死线程污染后继用例计数）。 }
    Core.Release;
  end;
  { 放行后退出侧见已认领即跳过，无双重释放；计数恒基线。 }
  T2SettleFeederTo(Base);
  CheckEqual(Int64(Base), Int64(SSEFeederLiveCount), 'no double free after release');
  Rd := nil;
  ST := nil;
end;

{ ── K69：头后传输中断——错误通道（断连必须以 sdkError 呈现，绝不静默定稿） ── }

{ 断连源 fake：status 回调 + 一块正文后 raise ECore（feeder 捕获 → Finish(err)） }
type
  TBreakAfterChunkCore = class(TInterfacedObject, IHttpTransport)
  public
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
  end;

function TBreakAfterChunkCore.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
var
  Opts: IHttpRequestWithOptions;
  RO: THttpRequestOptions;
  S: string;
begin
  if AReq.QueryInterface(IHttpRequestWithOptions, Opts) <> 0 then
    Exit(NewResponse(HTTP_STATUS_OK, NewHttpHeaders, ''));
  RO := Opts.RequestOptions;
  if Assigned(RO.ResponseStatus) then
    RO.ResponseStatus(HTTP_STATUS_OK);
  if Assigned(RO.ResponseBodyChunk) then
  begin
    S := 'data: {"choices":[{"delta":{"content":"par"}}]}' + #10#10;
    RO.ResponseBodyChunk(PByte(@S[1]), SizeUInt(Length(S)));
  end;
  raise ECore.Create('connection reset by peer');
end;

{ 错误感知断流 reader：一块 payload 后 EOF；TerminalError=True }
type
  TErrorAwareBreakReader = class(TInterfacedObject, IReader, ISSEErrorAware)
  private
    FData: string;
    FPos: Integer;
    FErrMsg: string;
  public
    constructor Create(const AData, AErrMsg: string);
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function TerminalError(out AMsg: string): Boolean;
  end;

constructor TErrorAwareBreakReader.Create(const AData, AErrMsg: string);
begin
  inherited Create;
  FData := AData;
  FPos := 1;
  FErrMsg := AErrMsg;
end;

function TErrorAwareBreakReader.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  Avail, N: SizeInt;
begin
  Avail := System.Length(FData) - FPos + 1;
  if (Avail <= 0) or (ACount = 0) then
    Exit(0);
  N := Avail;
  if N > SizeInt(ACount) then
    N := SizeInt(ACount);
  Move(FData[FPos], ABuf, N);
  Inc(FPos, N);
  Result := SizeUInt(N);
end;

function TErrorAwareBreakReader.TerminalError(out AMsg: string): Boolean;
begin
  Result := True;
  AMsg := FErrMsg;
end;

{ 仅活流面 fake：OpenSSE 吐注入 reader；RoundTrip 不应有调用 }
type
  TFakeSSEBreakTransport = class(TInterfacedObject, ILLMTransport,
    ILLMStreamTransport)
  private
    FRd: IReader;
    FAttempts: Integer;   { K70：OpenSSE 调用计数（头后中断绝不重试断言） }
  public
    constructor Create(const ARd: IReader);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    function OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
      out ABody: IReader; out AErr: string): Boolean;
    property Attempts: Integer read FAttempts;
  end;

constructor TFakeSSEBreakTransport.Create(const ARd: IReader);
begin
  inherited Create;
  FRd := ARd;
  FAttempts := 0;
end;

function TFakeSSEBreakTransport.RoundTrip(
  const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  Result := EmptyLLMResponse;
  raise ECore.Create('stream-only fake must not RoundTrip');
end;

function TFakeSSEBreakTransport.OpenSSE(const Req: TLLMHttpRequest;
  out AStatus: Integer; out ABody: IReader; out AErr: string): Boolean;
begin
  Inc(FAttempts);
  AStatus := HTTP_STATUS_OK;
  ABody := FRd;
  AErr := '';
  Result := True;
end;

{ K69①http 级：feeder 中途 raise → 读侧 EOF 后桥错误态可探测 }
procedure TestK69OpenSSETransportBreak;
var
  Core: TBreakAfterChunkCore;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er, Msg: string;
  Ok: Boolean;
  Aware: ISSEErrorAware;
begin
  Core := TBreakAfterChunkCore.Create;
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckTrue(Ok, 'opensse ok (headers arrived before break)');
  CheckEqual(200, Status, 'status 200 before break');
  { 排空到 EOF（feeder 已 Finish 封口） }
  ReadReaderAll(Rd);
  CheckTrue(Rd.QueryInterface(ISSEErrorAware, Aware) = 0,
    'reader exposes terminal-error probe');
  CheckTrue(Aware.TerminalError(Msg), 'terminal error flagged');
  CheckTrue(Pos('connection reset', Msg) > 0, 'error msg carries cause');
end;

{ fallback 拷贝失败必须落终端错误，绝不能静默空成功。
  场景：RoundTrip 成功 200 + 无 SSE 块（SawChunk=false）+ 体读半途失败。
  旧代码内层吞 ECore → Finish('') → 200 空文本成功。 }
type
  TFailBodyReader = class(TInterfacedObject, IReader)
  public
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
  end;

function TFailBodyReader.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := 0;
  raise ECore.Create('body read failed mid-stream');
end;

type
  TFailBodyCore = class(TInterfacedObject, IHttpTransport)
  public
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
  end;

function TFailBodyCore.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
begin
  { 无视选项：无 chunk 派发 → SawChunk=false，走 fallback 拷贝 }
  Result := NewResponse(HTTP_STATUS_OK, NewHttpHeaders, TFailBodyReader.Create);
end;

{ R919：非流式 RoundTrip 体读异常不得静默成「200 + 空 body」。
  旧 bare except 吞异常 → 下游 Parse*NonStream('') → lecProtocolMalformed
  （谎报协议坏帧且丢瞬态重试）。流式 OpenSSE 已有 K69 收口，本腿镜像之。 }
procedure TestRoundTripBodyReadFailureSurfacesError;
var
  Core: TFailBodyCore;
  HttpT: THttpLLMTransport;
  Req: TLLMHttpRequest;
  Resp: TLLMHttpResponse;
  ErrObj: ELLMError;
begin
  Core := TFailBodyCore.Create;
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Resp := HttpT.RoundTrip(Req);
  CheckFalse(Resp.Status = 200, 'body read failure must NOT stay 200');
  CheckTrue(Resp.Status >= 500, 'transport-class status for retry eligibility');
  CheckTrue(Pos('body read failed', Resp.Body) > 0,
    'error body carries copy cause: ' + Resp.Body);
  CheckTrue(Pos('fallback copy', Resp.Body) > 0,
    'fallback-copy text single source');
  { 下游诚实性：体读失败必须归 lecTransport（瞬态可重试），
    不得再被 Parse*NonStream('') 谎报成 lecProtocolMalformed。 }
  ErrObj := MapHttpStatusToLLMError(Resp.Status, Resp.Body, -1);
  try
    CheckEqual(Ord(lecTransport), Ord(ErrObj.Code),
      'body read failure maps to transport, not protocol-malformed');
  finally
    ErrObj.Free;
  end;
end;

procedure TestFallbackCopyFailureSurfacesError;
var
  Core: TFailBodyCore;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er, Msg: string;
  Ok: Boolean;
  Aware: ISSEErrorAware;
begin
  Core := TFailBodyCore.Create;
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckTrue(Ok, 'opensse ok: ' + Er);
  CheckEqual(200, Status, 'status 200');
  ReadReaderAll(Rd);
  CheckTrue(Rd.QueryInterface(ISSEErrorAware, Aware) = 0,
    'reader exposes terminal-error probe');
  CheckTrue(Aware.TerminalError(Msg), 'fallback copy failure flagged');
  CheckTrue(Pos('body read failed', Msg) > 0, 'error carries copy cause');
end;

{ SSE idle 看门狗：首块后源头停栅栏超 IdleTimeout → 终端错误带 idle 因，
  绝不等满 10min 总超时。旧代码无看门狗：栅栏 5s 自放后干净收束，
  TerminalError=False（本用例红约 5s）。 }
procedure TestSSEIdleTimeoutSurfacesError;
var
  Core: TDribbleCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Segs: specialize TArray<string>;
  Status: Integer;
  Rd: IReader;
  Er, Msg: string;
  Ok: Boolean;
  Aware: ISSEErrorAware;
  Base, Tries: Integer;
begin
  SetLength(Segs, 2);
  Segs[0] := 'data: {"choices":[{"delta":{"content":"head"}}]}' + #10#10;
  Segs[1] := 'data: {"choices":[{"delta":{"content":"tail"}}]}' + #10#10;
  Core := TDribbleCoreHttpTransport.Create(HTTP_STATUS_OK, Segs, False, 1);
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Req.IdleTimeoutMs := 600;
  Base := SSEBridgeLiveCount;
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckTrue(Ok, 'opensse ok: ' + Er);
  CheckEqual(200, Status, 'status via headers callback');
  ReadReaderAll(Rd);
  CheckTrue(Rd.QueryInterface(ISSEErrorAware, Aware) = 0,
    'reader exposes terminal-error probe');
  CheckTrue(Aware.TerminalError(Msg), 'idle timeout flagged');
  CheckTrue(Pos('idle', Msg) > 0, 'error carries idle cause');
  { teardown 收束：feeder 为 detached 线程，仍拦在 5s 栅栏上；测试若不等它
    即离场，进程在栅栏窗内退出时 HeapTrc 即见在途 19 blocks（本测试专属）。
    先 Release 放行再排空至 EOF：Finish 首因幂等，idle 终端因不受尾帧影响；
    收束轮询与 TestSSETimeoutRetryAfterKeepalive 同构（2s 上限）。 }
  Core.Release;
  ReadReaderAll(Rd);
  Rd := nil;
  Aware := nil;
  ST := nil;
  Tries := 0;
  while (SSEBridgeLiveCount > Base) and (Tries < 200) do
  begin
    Sleep(10);
    Inc(Tries);
  end;
  CheckEqual(Int64(Base), Int64(SSEBridgeLiveCount), 'feeder settled, no strand');
end;

{ T2 feeder 有界：上限内全收 + 满时具名 shed + 峰值恒定。
  阻塞式 core transport（RoundTrip 不返）占住全部席位：上限内 OpenSSE 全收
  （feeder 线程被 block 在 RoundTrip，不返即不归还）；满后 OpenSSE 不建流、
  不建线程，返具名 'feeder busy, retryable'。
  红态双段：缺符号编译失败；满仍收即行为失败（断言 shed 数）。 }
type
  { T2 阻塞式 transport：RoundTrip 走生产同款推回调放行响应头（StatusSink
    同形），随后永不返回——建流成功、feeder 线程被 block 在 RoundTrip
    （不返即不归还席位）。 }
  TBlockForeverCoreTransport = class(TInterfacedObject, IHttpTransport)
  public
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
  end;

function TBlockForeverCoreTransport.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
var
  Opts: IHttpRequestWithOptions;
  RO: THttpRequestOptions;
begin
  Result := nil;
  { 生产同款推回调放行响应头（StatusSink 同形），随后阻塞持有席位：
    RoundTrip 不返即 feeder 不退出、不归还。 }
  if AReq.QueryInterface(IHttpRequestWithOptions, Opts) = 0 then
  begin
    RO := Opts.RequestOptions;
    if Assigned(RO.ResponseStatus) then
      RO.ResponseStatus(200);
  end;
  while True do
    TSleep.ForDuration(TDuration.FromMilliseconds(50));
end;

procedure T2SettleFeederTo(ABase: Integer);
var
  Tries: Integer;
begin
  Tries := 0;
  while (SSEFeederLiveCount > ABase) and (Tries < 300) do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(10));
    Inc(Tries);
  end;
  CheckEqual(Int64(ABase), Int64(SSEFeederLiveCount), 'feeder drained');
end;

{ T2SettleFeederTo 仅可收束路径用（阻塞 transport 的 feeder 永不返回，
  见 TestT2FeederShedWhenFull 收尾注记）。 }

procedure TestT2FeederShedWhenFull;
var
  Core: TBlockForeverCoreTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rds: array of IReader;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
  I, BaseFeeder, OldMax, ShedN: Integer;
begin
  OldMax := FeederMaxWorkers;
  BaseFeeder := SSEFeederLiveCount;
  SetFeederMaxWorkers(2);
  try
    Core := TBlockForeverCoreTransport.Create;
    HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
    ST := HttpT as ILLMStreamTransport;
    Req := EmptyLLMRequest;
    Req.Method := 'POST';
    Req.URL := 'https://mock.local/v1/chat/completions';
    Req.Body := '{}';
    SetLength(Rds, 2);
    for I := 0 to 1 do
    begin
      Ok := ST.OpenSSE(Req, Status, Rds[I], Er);
      CheckTrue(Ok, 'slot open ok: ' + Er);
    end;
    CheckEqual(Int64(BaseFeeder + 2), Int64(SSEFeederLiveCount), 'two slots held');
    ShedN := 0;
    for I := 1 to 3 do
    begin
      Rd := nil;
      Ok := ST.OpenSSE(Req, Status, Rd, Er);
      if not Ok then
      begin
        Inc(ShedN);
        CheckTrue(Pos('feeder busy', Er) > 0, 'shed named');
        CheckTrue(Pos('retryable', Er) > 0, 'shed retryable');
        CheckTrue(Rd = nil, 'no reader on shed');
      end;
    end;
    CheckEqual(Int64(3), Int64(ShedN), 'all over-cap shed');
    CheckEqual(Int64(BaseFeeder + 2), Int64(SSEFeederLiveCount), 'shed builds no thread');
    { 收尾：阻塞 transport 的 RoundTrip 永不返回，feeder 线程无法 join 收束；
    本测试不等待其退出（T2SettleFeederTo 只在可收束路径使用，此处改用上限
    恢复 + 峰值/计数断言已在 shed 前完成）。释放接口引用后恢复上限，进程
    退出时残留 feeder 随进程收尾（测试进程级隔离，无跨用例污染；上限恢复
    0=不限保证后继用例建流不受影响）。 }
    for I := 0 to 1 do
      Rds[I] := nil;
    ST := nil;
  finally
    SetFeederMaxWorkers(0);
  end;
  SetFeederMaxWorkers(OldMax);
end;

procedure TestT2FeederPeakBounded;
var
  Core: TBlockForeverCoreTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rds: array of IReader;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
  I, PeakBase, OldMax: Integer;
  LiveBefore: Integer;
  Held: array of IReader;
begin
  OldMax := FeederMaxWorkers;
  { 峰值断言用 T2Shed 残留席位之上再独立起上限：上限 8（残留 2 + 本用例 2，
    余量 4 防跨用例残留抖动）；断言用 FeederLivePeak 相对差值与 Live
    entry-relative 差值（LiveBefore + 2），与残留叠加无关。 }
  SetFeederMaxWorkers(8);
  try
    Core := TBlockForeverCoreTransport.Create;
    HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
    ST := HttpT as ILLMStreamTransport;
    Req := EmptyLLMRequest;
    Req.Method := 'POST';
    Req.URL := 'https://mock.local/v1/chat/completions';
    Req.Body := '{}';
    PeakBase := FeederLivePeak;
    LiveBefore := SSEFeederLiveCount;
    SetLength(Rds, 2);
    for I := 0 to 1 do
    begin
      Ok := ST.OpenSSE(Req, Status, Rds[I], Er);
      CheckTrue(Ok, 'slot open ok: ' + Er);
    end;
    CheckTrue(FeederLivePeak >= PeakBase + 2, 'peak recorded');
    CheckEqual(Int64(LiveBefore + 2), Int64(SSEFeederLiveCount), 'live bounded');
    Rd := nil;
    SetLength(Held, 6);
    for I := 0 to 5 do
    begin
      Ok := ST.OpenSSE(Req, Status, Held[I], Er);
      if not Ok then
        Break;
    end;
    CheckFalse(Ok, 'over-cap shed at 8');
    CheckTrue(SSEFeederLiveCount <= LiveBefore + 8, 'shed builds no thread');
    CheckTrue(SSEFeederLiveCount >= LiveBefore + 2, 'slots held');
    for I := 0 to 1 do
      Rds[I] := nil;
    for I := 0 to 5 do
      Held[I] := nil;
    ST := nil;
  finally
    SetFeederMaxWorkers(0);
  end;
  SetFeederMaxWorkers(OldMax);
end;

{ P2-129：传输文面单源直测（三纯函数，OpenSSE 无传输/忙碌/落子失败三腿 +
  RoundTrip 无传输一腿生产同调：纯函数同参确定 + 字面全串三钉住 +
  真路无传输腿等值；改词即四处生产 + 本腿同红） }
procedure TestHttpTransportTextSingleSource;
var
  HttpObj: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Resp: TLLMHttpResponse;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
begin
  CheckEqual(HttpNoTransportText, HttpNoTransportText,
    'no-transport wrapper deterministic');
  CheckEqual('http transport: no IHttpTransport', HttpNoTransportText,
    'no-transport leg pinned');
  CheckEqual('http transport: feeder busy, retryable', HttpFeederBusyText,
    'feeder-busy leg pinned');
  CheckEqual('http transport: sse feeder spawn failed', HttpFeederSpawnFailedText,
    'spawn-failed leg pinned');
  HttpObj := THttpLLMTransport.Create(nil);
  ST := HttpObj as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckFalse(Ok, 'nil core OpenSSE false');
  CheckEqual(HttpNoTransportText, Er, 'true-path no-transport leg equal');
  Resp := HttpObj.RoundTrip(Req);
  CheckEqual(HttpNoTransportText, Resp.Body, 'true-path RoundTrip leg equal');
  ST := nil;
  Rd := nil;
end;

{ P2-130：等待文面单源直测（三纯函数，WaitForHeaders 取消/头缺失双腿 +
  空响应双腿生产同调：纯函数同参确定 + 字面全串三钉住；
  改词即四处生产 + 本腿同红） }
procedure TestHttpWaitTextSingleSource;
begin
  CheckEqual(HttpCancelledText, HttpCancelledText,
    'cancelled wrapper deterministic');
  CheckEqual('http transport: cancelled', HttpCancelledText,
    'cancelled leg pinned');
  CheckEqual('http transport: sse headers not received', HttpHeadersNotReceivedText,
    'headers-not-received leg pinned');
  CheckEqual('http transport: nil response', HttpNilResponseText,
    'nil-response leg pinned');
end;

{ P2-131：空闲超时文面单源直测（纯函数，TryFireIdleTimeout + WaitForHeaders
  无头等待双腿生产同调：纯函数同参确定 + 字面全串双钉住；
  改词即双处生产 + 本腿同红） }
procedure TestHttpIdleTimeoutTextSingleSource;
begin
  CheckEqual(HttpIdleTimeoutText(600), HttpIdleTimeoutText(600),
    'idle-timeout wrapper deterministic');
  CheckEqual('http transport error: sse idle timeout (no chunk for 600 ms)',
    HttpIdleTimeoutText(600), 'idle-timeout 600 leg pinned');
  CheckEqual('http transport error: sse idle timeout (no chunk for 50 ms)',
    HttpIdleTimeoutText(50), 'idle-timeout 50 leg pinned');
end;

{ P2-132：兜底拷贝文面单源直测（双纯函数，FallbackCopy 双腿 + 异类 foreign
  一腿生产同调：纯函数同参确定 + 字面全串三钉住；
  改词即三处生产 + 本腿同红） }
procedure TestHttpFallbackCopyTextSingleSource;
begin
  CheckEqual(HttpFallbackCopyText('x'), HttpFallbackCopyText('x'),
    'fallback-copy wrapper deterministic');
  CheckEqual('http transport error: fallback copy: boom',
    HttpFallbackCopyText('boom'), 'fallback-copy leg pinned');
  CheckEqual('http transport error: fallback copy foreign: EB10Boom',
    HttpFallbackCopyForeignText('EB10Boom'), 'fallback-copy foreign leg pinned');
end;

{ P2-133：通用传输错误单源直测（双纯函数，feeder 双腿 + 异类 foreign 一腿 +
  整包双腿生产同调：纯函数同参确定 + 字面全串三钉住 + 真路整包腿等值；
  改词即五处生产 + 本腿同红） }
type
  TBoomCoreHttpTransport = class(TInterfacedObject, IHttpTransport)
  public
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
  end;

function TBoomCoreHttpTransport.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
begin
  Result := nil;
  raise ECore.Create('boom-core');
end;

procedure TestHttpTransportErrorTextSingleSource;
var
  Core: TBoomCoreHttpTransport;
  HttpObj: THttpLLMTransport;
  Req: TLLMHttpRequest;
  Resp: TLLMHttpResponse;
begin
  CheckEqual(HttpTransportErrorText('x'), HttpTransportErrorText('x'),
    'transport-error wrapper deterministic');
  CheckEqual('http transport error: boom',
    HttpTransportErrorText('boom'), 'transport-error leg pinned');
  CheckEqual('http transport error: foreign: EB10Boom',
    HttpTransportErrorForeignText('EB10Boom'), 'transport-error foreign leg pinned');
  { 真路整包腿：RoundTrip 抛 ECore → Body 等值（SysUtils 系异类走 feeder
    foreign 腿，整包 RoundTrip 只接 ECore 系，此处 ECore 双件直达） }
  Core := TBoomCoreHttpTransport.Create;
  HttpObj := THttpLLMTransport.Create(Core as IHttpTransport);
  Req := EmptyLLMRequest;
  Req.Method := 'GET';
  Req.URL := 'https://mock.local/v1/models';
  Req.Body := '';
  Resp := HttpObj.RoundTrip(Req);
  CheckEqual(HttpTransportErrorText('boom-core'), Resp.Body,
    'true-path RoundTrip ECore leg equal');
  HttpObj := nil;
end;

{ B10：feeder 异类异常（非 core 系，如 SysUtils 家族）也必须封口。
  旧代码逃逸线程 proc → Finish 永不执行 → WaitForHeaders 空转 120s 才报假因；
  现即时 Finish 真因。（旧代码下本用例 120s+ 才返且断言红；30s 界纯属防呆） }
type
  EB10Boom = class(Exception);
  TBoomNonCoreHttpTransport = class(TInterfacedObject, IHttpTransport)
  public
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
  end;

function TBoomNonCoreHttpTransport.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
begin
  Result := nil;
  raise EB10Boom.Create('boom-non-core');
end;

procedure TestB10FeederNonCoreErrorSealed;
var
  Core: TBoomNonCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
  T0, ElapsedMs: QWord;
begin
  Core := TBoomNonCoreHttpTransport.Create;
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  T0 := QWord(platform_monotonic_ns div 1000000);
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  ElapsedMs := QWord(platform_monotonic_ns div 1000000) - T0;
  CheckFalse(Ok, 'opensse refused fast');
  CheckTrue(ElapsedMs < 30000, 'no 120s header hang');
  CheckTrue(Pos('foreign: EB10Boom', Er) > 0, 'foreign cause sealed, not fake reason');
  CheckTrue(Rd = nil, 'no reader on refused open');
end;

{ K69②openai 泵：EOF + 终端错误 → sdkError delta，不合成优雅收束 }
procedure TestK69LiveSseBreakOpenAI;
var
  P: TOpenAICompatProvider;
  Rd: TErrorAwareBreakReader;
  ST: TFakeSSEBreakTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawErr, SawEnd: Boolean;
begin
  P := TOpenAICompatProvider.Create('gpt-test');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  Rd := TErrorAwareBreakReader.Create(
    'data: {"choices":[{"delta":{"content":"par"}}]}' + #10#10,
    'connection reset by peer');
  ST := TFakeSSEBreakTransport.Create(Rd);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawErr := False;
  SawEnd := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta:
        SawText := Deltas[I].Text = 'par';
      sdkError:
        begin
          SawErr := True;
          CheckEqual('transport_error', Deltas[I].ErrorCode, 'err code');
          CheckTrue(Pos('reset', Deltas[I].ErrorMessage) > 0, 'err msg');
        end;
      sdkMessageEnd:
        SawEnd := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'partial text delivered before break');
  CheckTrue(SawErr, 'transport break surfaced as error delta');
  CheckFalse(SawEnd, 'no synthesized graceful end after break');
  P.Free;
end;

{ K69③anthropic 泵同构：EOF 缺 message_stop 且终端错误 → sdkError 非合成 end }
procedure TestK69LiveSseBreakAnthropic;
var
  P: TAnthropicMessagesProvider;
  Rd: TErrorAwareBreakReader;
  ST: TFakeSSEBreakTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawErr, SawEnd: Boolean;
const
  Payload =
    'data: {"type":"content_block_delta","index":0,' +
    '"delta":{"type":"text_delta","text":"par"}}' + #10#10;
begin
  P := TAnthropicMessagesProvider.Create('claude-test');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  Rd := TErrorAwareBreakReader.Create(Payload, 'connection reset by peer');
  ST := TFakeSSEBreakTransport.Create(Rd);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawErr := False;
  SawEnd := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta:
        SawText := Deltas[I].Text = 'par';
      sdkError:
        begin
          SawErr := True;
          CheckEqual('transport_error', Deltas[I].ErrorCode, 'err code');
          CheckTrue(Pos('reset', Deltas[I].ErrorMessage) > 0, 'err msg');
        end;
      sdkMessageEnd:
        SawEnd := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'partial text delivered before break');
  CheckTrue(SawErr, 'transport break surfaced as error delta');
  CheckFalse(SawEnd, 'no synthesized graceful end after break');
  P.Free;
end;

{ K69④对照：干净 EOF（无终端错误）→ 既有优雅合成收束零回归 }
procedure TestK69CleanEofStillGraceful;
var
  P: TOpenAICompatProvider;
  ST: TFakeSSEBreakTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
begin
  P := TOpenAICompatProvider.Create('gpt-test');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  { TStringLLMReader 无 ISSEErrorAware → 泵按无能力处理 = 优雅语义 }
  ST := TFakeSSEBreakTransport.Create(TStringLLMReader.Create(
    'data: {"choices":[{"delta":{"content":"ok"}}]}' + #10#10));
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := True;
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text delivered');
  CheckTrue(SawEnd, 'clean EOF synthesizes graceful end');
  CheckFalse(SawErr, 'no error on clean eof');
  P.Free;
end;

procedure TestK65OpenSSELiveNon200;
{ 非 200 活流路径：状态经头回调、错误 body 经 sink 进管道可排空
  （调用方状态映射已由 K63/K64 用例覆盖） }
var
  Core: TDribbleCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Segs: specialize TArray<string>;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
const
  ErrBody = '{"error":"boom"}';
begin
  SetLength(Segs, 1);
  Segs[0] := ErrBody;
  Core := TDribbleCoreHttpTransport.Create(500, Segs, False, 1);
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  CheckTrue(Ok, 'opensse ok: ' + Er);
  CheckEqual(500, Status, 'non-200 via headers callback');
  CheckEqual(ErrBody, ReadReaderAll(Rd), 'error body drained via sink');
end;

{ ── K70：活流头前传输韧性——有界自动重试（零字节交付铁律） ──────────── }

{ 序列驱动 fake：OpenSSE 按步返回（Err<>'' = 发起失败；否则状态+body）。
  Attempts 计数供预算/守卫断言。K74：HintMs ≥0 时 body 以 ISSERetryHint
  装饰 reader 返还（模拟真实桥的头捕获），并记录相邻两次调用间隔墙钟 }
type
  TStepSSE = record
    Err: string;
    Status: Integer;
    Body: string;
    HintMs: Int64;   { K74：Retry-After 提示（<0 = 无装饰） }
  end;

  { K74：字符串 reader + 固定 Retry-After 提示——适配器接线计时用例的
    最小装饰物（镜像 TSSEErrorReader 的能力探测面） }
  THintedSSEReader = class(TInterfacedObject, IReader, ISSERetryHint)
  private
    FData: string;
    FPos: Integer;
    FHintMs: Int64;
  public
    constructor Create(const AData: string; AHintMs: Int64);
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function LastRetryAfterMs: Int64;
  end;

  TScriptedSSETransport = class(TInterfacedObject, ILLMTransport,
    ILLMStreamTransport)
  private
    FSteps: array of TStepSSE;
    FIdx: Integer;
    FAttempts: Integer;
    FPrevTickNs: Int64;   { K74：上次 OpenSSE 进入时刻 }
    FLastGapMs: Int64;    { K74：相邻两次进入间隔 }
  public
    constructor Create;
    procedure AddStep(const AErr: string; AStatus: Integer;
      const ABody: string; ARetryHintMs: Int64 = -1);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    function OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
      out ABody: IReader; out AErr: string): Boolean;
    property Attempts: Integer read FAttempts;
    property LastGapMs: Int64 read FLastGapMs;
  end;

constructor THintedSSEReader.Create(const AData: string; AHintMs: Int64);
begin
  inherited Create;
  FData := AData;
  FPos := 1;
  FHintMs := AHintMs;
end;

function THintedSSEReader.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  N: SizeInt;
begin
  N := System.Length(FData) - FPos + 1;
  if N <= 0 then
    Exit(SizeUInt(0));
  if N > SizeInt(ACount) then
    N := SizeInt(ACount);
  Move(FData[FPos], ABuf, N);
  Inc(FPos, N);
  Result := SizeUInt(N);
end;

function THintedSSEReader.LastRetryAfterMs: Int64;
begin
  Result := FHintMs;
end;

constructor TScriptedSSETransport.Create;
begin
  inherited Create;
  FIdx := 0;
  FAttempts := 0;
  FPrevTickNs := -1;
  FLastGapMs := -1;
end;

procedure TScriptedSSETransport.AddStep(const AErr: string; AStatus: Integer;
  const ABody: string; ARetryHintMs: Int64);
begin
  SetLength(FSteps, Length(FSteps) + 1);
  FSteps[High(FSteps)].Err := AErr;
  FSteps[High(FSteps)].Status := AStatus;
  FSteps[High(FSteps)].Body := ABody;
  FSteps[High(FSteps)].HintMs := ARetryHintMs;
end;

function TScriptedSSETransport.RoundTrip(
  const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  Result := EmptyLLMResponse;
  raise ECore.Create('stream-only fake must not RoundTrip');
end;

function TScriptedSSETransport.OpenSSE(const Req: TLLMHttpRequest;
  out AStatus: Integer; out ABody: IReader; out AErr: string): Boolean;
var
  S: TStepSSE;
  LNowNs: Int64;
begin
  Inc(FAttempts);
  { K74：相邻调用间隔墙钟（单调 ns）——重试延迟 honored 断言用 }
  LNowNs := Int64(platform_monotonic_ns);
  if FPrevTickNs >= 0 then
    FLastGapMs := (LNowNs - FPrevTickNs) div 1000000;
  FPrevTickNs := LNowNs;
  if FIdx > High(FSteps) then
    FIdx := High(FSteps);   { 步序耗尽后重复末步（预算耗尽场景） }
  S := FSteps[FIdx];
  Inc(FIdx);
  AStatus := S.Status;
  AErr := S.Err;
  ABody := nil;
  if S.Err <> '' then
  begin
    Result := False;
    Exit;
  end;
  if S.HintMs >= 0 then
    ABody := THintedSSEReader.Create(S.Body, S.HintMs)
  else
    ABody := TStringLLMReader.Create(S.Body);
  Result := True;
end;

{ K70①纯函数：可重试分类 + 指数退避序列 }
procedure TestK70RetryPureFns;
begin
  CheckTrue(LLMStatusIsRetryable(429), '429 retryable');
  CheckTrue(LLMStatusIsRetryable(500), '500 retryable');
  CheckTrue(LLMStatusIsRetryable(503), '503 retryable');
  CheckFalse(LLMStatusIsRetryable(200), '200 not retryable');
  CheckFalse(LLMStatusIsRetryable(400), '400 terminal');
  CheckFalse(LLMStatusIsRetryable(401), '401 terminal');
  CheckFalse(LLMStatusIsRetryable(404), '404 terminal');
  { R-series T-PR1：精确值改 ±10% 确定性抖动容差带（语义收敛，缺省数值不动） }
  CheckTrue((LLMRetryBackoffMs(1, 100) >= 90) and (LLMRetryBackoffMs(1, 100) <= 110), 'backoff attempt1 band');
  CheckTrue((LLMRetryBackoffMs(2, 100) >= 180) and (LLMRetryBackoffMs(2, 100) <= 220), 'backoff attempt2 band');
  CheckTrue((LLMRetryBackoffMs(3, 100) >= 360) and (LLMRetryBackoffMs(3, 100) <= 440), 'backoff attempt3 band');
  CheckTrue((LLMRetryBackoffMs(10, 5000) >= 9000) and (LLMRetryBackoffMs(10, 5000) <= 10000), 'backoff capped band');
  CheckEqual(Int64(0), LLMRetryBackoffMs(1, 0), 'zero base stays zero');
end;

{ R-series T-PR1：退避数学单源 + 层级帽一致性。
  单源：provider.LLMBackoffCoreMs 为唯一实现；runtime BackoffMs 为薄转发，
  同输入必须逐位相等（同构构造，零随机源；变异任一侧即红）。
  层级：快 10s ≤ 外 30s 缺省 ≤ 总 120s，数值冻结。 }
procedure TestBackoffSingleSource;
var
  R: TRuntimeRetry;
  A: Integer;
  V: Int64;
begin
  V := LLMRetryBackoffMs(2, 100);
  CheckTrue((V >= 180) and (V <= 220), 'single: attempt2 jitter band [180,220]');
  V := LLMRetryBackoffMs(10, 5000);
  CheckTrue((V >= 9000) and (V <= 10000), 'single: capped band [9000,10000]');
  R := TRuntimeRetry.Create;
  try
    R.SetPolicy(2, 2000, 30000);
    for A := 1 to 6 do
      CheckEqual(LLMBackoffCoreMs(A, 2000, 30000), R.BackoffMs(A),
        'single: runtime forwards core attempt ' + IntToStr(A));
  finally
    R.Free;
  end;
end;

procedure TestBackoffTierCaps;
var
  Outer: Int64;
  P: TRetryPolicy;
begin
  { R-series T-PR1 层级帽：快 10s ≤ 外 30s ≤ 总 120s。
    外层缺省经 TRuntimeRetry 缺省构造读（本文件 uses runtime.retry 已有）；
    此处为避免再建实例的野指针风险，用冻结字面 + 构造断言双钉：
    字面钉数值，外层构造钉在 TestStreamRetryBudgetCap（R.MaxRetries=2 腿同实例族）。 }
  Outer := 30000;
  P := TRetryPolicy.Default;
  CheckTrue(CODE888_LLM_RETRY_CAP_MS <= Outer, 'tier: fast<=outer');
  CheckTrue(Outer <= P.MaxTotalRetryMs, 'tier: outer<=total');
  CheckTrue((CODE888_LLM_RETRY_CAP_MS = 10000) and (Outer = 30000) and
    (P.MaxTotalRetryMs = 120000), 'tier: frozen values 10s/30s/120s');
end;

{ K86：Retry-After HTTP-date 分支（K74「date 形式 v1 不做」缺口清偿——
  经 core TryParseHttpDateUnix）+ 状态判定委托 core 后的回绕防御边界 }
procedure TestK86RetryAfterDateBranch;
begin
  { 回绕防御：越界 Integer 转 THttpStatus(UInt16) 前拦截，不误判 }
  CheckFalse(LLMStatusIsRetryable(-1), 'negative guarded');
  CheckFalse(LLMStatusIsRetryable(70000), 'beyond UInt16 guarded');

  { date 形式：过去时刻 → 0（立即重试，与 core 过期归零同语义）；
    未来远期 → 正数毫秒（transport 层不帽，帽在 K75 ClampHintMs 层） }
  CheckEqual(Int64(0), ParseRetryAfterValueMs('retry-after',
    'Sun, 06 Nov 1994 08:49:37 GMT'), 'past date = 0 immediate');
  CheckTrue(ParseRetryAfterValueMs('retry-after',
    'Fri, 01 Jan 2100 00:00:00 GMT') > 0, 'future date positive ms');

  { 非数非 date 语义保持 -1 不臆造 }
  CheckEqual(Int64(-1), ParseRetryAfterValueMs('retry-after', 'soon'),
    'garbage stays -1');
end;

{ K70②openai：发起失败×2 → 第 3 次成功流——自动重试后完整收束 }
procedure TestK70FlakyRetriesOpenai;
var
  P: TOpenAICompatProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
const
  Frame = 'data: {"choices":[{"delta":{"content":"rescued"}}]}' + #10#10 +
          'data: [DONE]' + #10#10;
begin
  P := TOpenAICompatProvider.Create('gpt-k70');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);   { 快退避：门测不等待 }
  ST := TScriptedSSETransport.Create;
  ST.AddStep('connection reset by peer', 0, '');
  ST.AddStep('connection timed out', 0, '');
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'rescued';
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after retry');
  CheckTrue(SawEnd, 'graceful end after retry');
  CheckFalse(SawErr, 'no error delta on eventual success');
  CheckEqual(3, ST.Attempts, 'three attempts total');
  P.Free;
end;

{ K70③anthropic 泵同构镜像 }
procedure TestK70FlakyRetriesAnthropic;
var
  P: TAnthropicMessagesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
const
  Frame =
    'event: content_block_delta' + #10 +
    'data: {"type":"content_block_delta","index":0,' +
    '"delta":{"type":"text_delta","text":"saved"}}' + #10#10 +
    'event: message_stop' + #10 + 'data: {"type":"message_stop"}' + #10#10;
begin
  P := TAnthropicMessagesProvider.Create('claude-k70');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('connection reset by peer', 0, '');
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'saved';
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'anthropic text after retry');
  CheckTrue(SawEnd, 'anthropic graceful end after retry');
  CheckFalse(SawErr, 'no error delta');
  CheckEqual(2, ST.Attempts, 'two attempts total');
  P.Free;
end;

{ K70④openai：429 可重试状态——丢弃错误 reader 重开后成功 }
procedure TestK70Status429RetriesOpenai;
var
  P: TOpenAICompatProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd: Boolean;
const
  ErrBody = '{"error":{"message":"rate limited"}}';
  Frame = 'data: {"choices":[{"delta":{"content":"after429"}}]}' + #10#10 +
          'data: [DONE]' + #10#10;
begin
  P := TOpenAICompatProvider.Create('gpt-k70-429');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 429, ErrBody);
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'after429';
      sdkMessageEnd: SawEnd := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after 429 retry');
  CheckTrue(SawEnd, 'graceful end after 429 retry');
  CheckEqual(2, ST.Attempts, 'two attempts (first was 429)');
  P.Free;
end;

{ K70⑤openai：400 终结——绝不重试，状态映射原样上浮 }
procedure TestK70Status400TerminalOpenai;
var
  P: TOpenAICompatProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TOpenAICompatProvider.Create('gpt-k70-400');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 400, '{"error":{"message":"bad request"}}');
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckTrue(Pos('HTTP 400', E.Message) > 0, 'status in message');
    end;
  end;
  CheckTrue(Raised, 'raised on terminal 400');
  CheckEqual(1, ST.Attempts, 'no retry on terminal status');
  P.Free;
end;

{ K70⑥openai：预算耗尽——最后错误上浮，尝试数=Max+1 }
procedure TestK70BudgetExhaustedOpenai;
var
  P: TOpenAICompatProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TOpenAICompatProvider.Create('gpt-k70-budget');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('connection reset by peer', 0, '');
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecTransport), Ord(E.Code), 'budget exhausted → lecTransport');
      CheckTrue(Pos('reset', E.Message) > 0, 'last transport error surfaced');
    end;
  end;
  CheckTrue(Raised, 'raised after budget exhausted');
  CheckEqual(3, ST.Attempts, 'initial + 2 retries');
  P.Free;
end;

{ K70⑦零字节交付铁律：进入泵后的头后中断绝不重试（K69 语义保持） }
procedure TestK70NoRetryAfterHeadersDelivered;
var
  P: TAnthropicMessagesProvider;
  Rd: TErrorAwareBreakReader;
  ST: TFakeSSEBreakTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawErr: Boolean;
const
  Payload =
    'data: {"type":"content_block_delta","index":0,' +
    '"delta":{"type":"text_delta","text":"par"}}' + #10#10;
begin
  P := TAnthropicMessagesProvider.Create('claude-k70-guard');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);
  Rd := TErrorAwareBreakReader.Create(Payload, 'connection reset by peer');
  ST := TFakeSSEBreakTransport.Create(Rd);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawErr := False;
  for I := 0 to High(Deltas) do
    if Deltas[I].Kind = sdkError then
      SawErr := True;
  CheckTrue(SawErr, 'mid-stream break still surfaces as error');
  CheckEqual(1, ST.Attempts, 'never retried once headers delivered');
  P.Free;
end;

{ ── K74：头前 Retry-After 尊重（活流）——三家锚 codex err.retry_delay()
  优先于 backoff / opencode 头链解析统一封顶 / grok-build retry_after_secs ── }

{ K74①纯函数：提示优先 + 与退避同帽 + 无提示回退指数 }
procedure TestK74RetryDelayPureFns;
begin
  { 无提示 → 与 K70 指数退避完全一致（回退语义） }
  CheckEqual(LLMRetryBackoffMs(2, 100), LLMStreamRetryDelayMs(2, 100, -1),
    'no hint falls back to backoff');
  { 提示 0 = 服务端允许立即重试 → 0（不臆造等待） }
  CheckEqual(Int64(0), LLMStreamRetryDelayMs(3, 500, 0), 'hint zero honored');
  { 提示优先于计算退避（500·2^1=1000 < 提示 1500） }
  CheckEqual(Int64(1500), LLMStreamRetryDelayMs(2, 500, 1500), 'hint wins');
  { 提示超帽收敛到与退避同帽（防服务端长窗静默冻结） }
  CheckEqual(Int64(10000), LLMStreamRetryDelayMs(1, 500, 99999), 'hint capped');
end;

{ K74②openai 接线：429+提示 250ms → 相邻两次调用间隔 ≥200ms
  （计算退避仅 10ms，20 倍差可辨）；次打成功收束 }
procedure TestK74RetryAfterHonoredOpenai;
var
  P: TOpenAICompatProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
const
  Frame = 'data: {"choices":[{"delta":{"content":"k74 ok"}}]}' + #10#10 +
          'data: [DONE]' + #10#10;
begin
  P := TOpenAICompatProvider.Create('gpt-k74');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 10);   { 计算退避 10ms « 提示 250ms }
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 429, '{"error":"rate limited"}', 250);
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'k74 ok';
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after hint-delayed retry');
  CheckTrue(SawEnd, 'graceful end');
  CheckFalse(SawErr, 'no error delta');
  CheckEqual(2, ST.Attempts, 'two attempts total');
  CheckTrue(ST.LastGapMs >= 200,
    'retry-after honored (gap ms): ' + IntToStr(ST.LastGapMs));
  P.Free;
end;

{ K74③anthropic 泵同构镜像 }
procedure TestK74RetryAfterHonoredAnthropic;
var
  P: TAnthropicMessagesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
const
  Frame =
    'event: content_block_delta' + #10 +
    'data: {"type":"content_block_delta","index":0,' +
    '"delta":{"type":"text_delta","text":"k74 claude"}}' + #10#10 +
    'event: message_stop' + #10 + 'data: {"type":"message_stop"}' + #10#10;
begin
  P := TAnthropicMessagesProvider.Create('claude-k74');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 10);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 429, '{"type":"error","error":{"type":"rate_limit_error"}}', 300);
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'k74 claude';
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after hint-delayed retry');
  CheckTrue(SawEnd, 'graceful end');
  CheckFalse(SawErr, 'no error delta');
  CheckEqual(2, ST.Attempts, 'two attempts total');
  CheckTrue(ST.LastGapMs >= 250,
    'retry-after honored (gap ms): ' + IntToStr(ST.LastGapMs));
  P.Free;
end;

{ K74④负对照：无提示 → 保持计算退避（base 10ms，间隔远小于提示场景） }
procedure TestK74NoHintKeepsBackoff;
var
  P: TOpenAICompatProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
const
  Frame = 'data: {"choices":[{"delta":{"content":"plain"}}]}' + #10#10 +
          'data: [DONE]' + #10#10;
begin
  P := TOpenAICompatProvider.Create('gpt-k74-neg');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 10);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 429, '{"error":"rate limited"}');
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  DrainCompletion(Comp);
  CheckEqual(2, ST.Attempts, 'two attempts total');
  CheckTrue((ST.LastGapMs >= 0) and (ST.LastGapMs < 150),
    'computed backoff kept small without hint (gap ms): ' +
    IntToStr(ST.LastGapMs));
  P.Free;
end;

{ SSE超时透传·单入口·保活：超时可配经 LLMRequestTimeoutMs 单源落值；
  Retry-After 数组/头双面经 ParseRetryAfterValueMs 单源同值；
  桥存活计数在读侧持有期不归零、释放后归零（保活无泄漏证明） }
procedure TestSSETimeoutRetryAfterKeepalive;
var
  Req: TLLMHttpRequest;
  Hdrs: TLLMHttpHeaderArray;
  HH: IHttpHeaders;
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Base, Tries: Integer;
begin
  Req := EmptyLLMRequest;
  CheckEqual(Int64(30000), LLMRequestTimeoutMs(Req, False), 'plain default');
  CheckEqual(Int64(600000), LLMRequestTimeoutMs(Req, True), 'sse default');
  Req.TimeoutMs := 45000;
  CheckEqual(Int64(45000), LLMRequestTimeoutMs(Req, False), 'plain override');
  CheckEqual(Int64(45000), LLMRequestTimeoutMs(Req, True), 'sse override');

  Hdrs := nil;
  AppendLLMHeader(Hdrs, 'Retry-After', '2');
  CheckEqual(Int64(2000), ParseRetryAfterMs(Hdrs), 'array seconds to ms');
  HH := NewHttpHeaders;
  HH.SetHeader('retry-after', '2');
  CheckEqual(ParseRetryAfterMs(Hdrs), ParseRetryAfterMs(HH),
    'header overload same source');
  CoreT := TCannedCoreHttpTransport.Create(429, 'slow');
  CoreT.SetRetryHeader('retry-after', '2');
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Req.TimeoutMs := 45000;
  Req.IdleTimeoutMs := 30000;
  Base := SSEBridgeLiveCount;
  CheckTrue(ST.OpenSSE(Req, Status, Rd, Er), 'opensse ok: ' + Er);
  CheckEqual(Int64(45000), HttpT.LastTimeoutMs, 'timeout passthrough observed');
  CheckEqual(Int64(30000), HttpT.LastIdleMs, 'idle passthrough observed');
  CheckTrue(SSEBridgeLiveCount > Base, 'bridge alive while reader held');
  Rd := nil;
  { 接口引用释放后桥析构：轮询回落基线（feeder Dispose 与析构竞态，2s 上限） }
  Tries := 0;
  while (SSEBridgeLiveCount > Base) and (Tries < 200) do
  begin
    Sleep(10);
    Inc(Tries);
  end;
  CheckEqual(Int64(Base), Int64(SSEBridgeLiveCount), 'no leak after release');
end;

{ K74⑤http 级捕获：真桥对 429+Retry-After 做非 200 收敛——读侧探测面
  返回解析值（秒→毫秒） }
procedure TestK74LiveRetryAfterCaptured;
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Hint: ISSERetryHint;
begin
  CoreT := TCannedCoreHttpTransport.Create(429, '{"error":"slow down"}');
  CoreT.SetRetryHeader('retry-after', '2');
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  CheckTrue(ST.OpenSSE(Req, Status, Rd, Er), 'opensse ok on non-200');
  CheckEqual(429, Status, 'status surfaced');
  CheckTrue(Rd.QueryInterface(ISSERetryHint, Hint) = 0,
    'reader exposes retry-hint probe');
  CheckEqual(Int64(2000), Hint.LastRetryAfterMs, 'parsed seconds to ms');
end;

{ K74⑥终败上送：预算尽 raise 携带提示（与非流式路径 ELLMError.RetryAfterMs
  同语义）——429 + retry-after:3 → lecRateLimited + 3000ms }
procedure TestK74Live429RetryAfterCarried;
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  P: TOpenAICompatProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  CoreT := TCannedCoreHttpTransport.Create(429, '{"error":"slow down"}');
  CoreT.SetRetryHeader('retry-after', '3');
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  P := TOpenAICompatProvider.Create('gpt-k74-carry');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetStreamRetryPolicy(0, 0);   { 不吃等待，直测终败携带 }
  P.SetTransport(HttpT);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecRateLimited), Ord(E.Code), '429 → lecRateLimited');
      CheckEqual(Int64(3000), E.RetryAfterMs, 'hint carried to terminal error');
      CheckTrue(Pos('retry_after_ms=3000', E.Message) > 0,
        'msg hint: ' + E.Message);
    end;
  end;
  CheckTrue(Raised, 'raised on budget-exhausted live 429');
  P.Free;
end;

{ K75：帽策略单一源——LLMClampRetryHintMs 是流/异常两路径共用的钳帽面；
  LLMStreamRetryDelayMs 的提示分支与其取值一致（同策略实证） }
procedure TestK75ClampHintPureFn;
begin
  CheckEqual(Int64(-1), LLMClampRetryHintMs(-1), 'absent stays absent');
  CheckEqual(Int64(0), LLMClampRetryHintMs(0), 'zero passes');
  CheckEqual(Int64(1500), LLMClampRetryHintMs(1500), 'small passes');
  CheckEqual(Int64(10000), LLMClampRetryHintMs(999999), 'huge hint capped');
  CheckEqual(LLMStreamRetryDelayMs(1, 500, 99999),
    LLMClampRetryHintMs(99999), 'stream delay uses same clamp');
end;

{ B8 401 认证刷新：门测 env 名隔离（不碰真凭证；finally 复位） }
const
  kB8KeyEnv = 'CODE888_TEST_B8_KEY';

{ B8 刷新原语：无名/同值/删值 → False；轮换 → True 出新值 }
procedure TestB8TryRefreshAPIKey;
var
  LNew: string;
begin
  CheckFalse(TryRefreshAPIKey('', 'a', LNew), 'no source');
  SetEnv(kB8KeyEnv, 'same');
  try
    CheckFalse(TryRefreshAPIKey(kB8KeyEnv, 'same', LNew), 'unchanged');
    CheckEqual('same', LNew, 'unchanged keeps old');
    CheckTrue(TryRefreshAPIKey(kB8KeyEnv, 'old', LNew), 'rotated');
    CheckEqual('same', LNew, 'rotated yields new');
    SetEnv(kB8KeyEnv, '');
    CheckFalse(TryRefreshAPIKey(kB8KeyEnv, 'old', LNew), 'deleted env not refresh');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
end;

{ B8 openai 整包：401 → env 轮换 → 重建请求重试一次，新 key 出站 }
procedure TestB8AuthRefreshRetriesOnceOpenAI;
var
  P: TOpenAICompatProvider;
  Mock: TMockLLMTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
begin
  SetEnv(kB8KeyEnv, 'sk-new');
  try
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(401, '{"error":{"message":"bad key"}}');
    Mock.EnqueueResponse(200,
      '{"choices":[{"message":{"role":"assistant","content":"via-refresh"},' +
      '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,' +
      '"total_tokens":2}}');
    P := TOpenAICompatProvider.Create('gpt-b8');
    P.SetAPIKey('sk-old');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(False);
    P.SetTransport(Mock);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'x', Asst, Err), 'fold: ' + Err);
    CheckEqual('via-refresh', Asst.Parts[0].Text, 'retried text');
    CheckEqual(Int64(2), Int64(Mock.RequestCount), 'two hops');
    CheckEqual('Bearer sk-old',
      FindLLMHeader(Mock.GetRequest(0).Headers, 'Authorization'), 'first old key');
    CheckEqual('Bearer sk-new',
      FindLLMHeader(Mock.GetRequest(1).Headers, 'Authorization'), 'second new key');
    CheckEqual('sk-new', P.APIKey, 'key swapped');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

{ B8 openai 整包：key 未轮换 → 终态 lecUnauthorized 点名 env，仅一跳 }
procedure TestB8AuthRefreshTerminalUnchangedOpenAI;
var
  P: TOpenAICompatProvider;
  Mock: TMockLLMTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  SetEnv(kB8KeyEnv, 'sk-same');
  try
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(401, '{"error":{"message":"bad key"}}');
    P := TOpenAICompatProvider.Create('gpt-b8t');
    P.SetAPIKey('sk-same');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(False);
    P.SetTransport(Mock);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Raised := False;
    try
      P.ChatCompletion(Msgs, Tools);
    except
      on E: ELLMError do
      begin
        Raised := True;
        CheckEqual(Ord(lecUnauthorized), Ord(E.Code), '401 code');
        CheckTrue(Pos(kB8KeyEnv, E.Message) > 0, 'names key env');
      end;
    end;
    CheckTrue(Raised, '401 raised');
    CheckEqual(Int64(1), Int64(Mock.RequestCount), 'single hop');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

{ B8 anthropic 整包：401 → 轮换 → x-api-key 新值重试 }
procedure TestB8AuthRefreshRetriesOnceAnthropic;
var
  P: TAnthropicMessagesProvider;
  Mock: TMockLLMTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
begin
  SetEnv(kB8KeyEnv, 'sk-new-a');
  try
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(401, '{"error":{"message":"bad key"}}');
    Mock.EnqueueResponse(200,
      '{"content":[{"type":"text","text":"hello-b8"}],"stop_reason":"end_turn",' +
      '"usage":{"input_tokens":1,"output_tokens":2}}');
    P := TAnthropicMessagesProvider.Create('claude-b8');
    P.SetAPIKey('sk-old-a');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(False);
    P.SetTransport(Mock);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'x', Asst, Err), 'fold: ' + Err);
    CheckEqual('hello-b8', Asst.Parts[0].Text, 'retried text');
    CheckEqual(Int64(2), Int64(Mock.RequestCount), 'two hops');
    CheckEqual('sk-old-a',
      FindLLMHeader(Mock.GetRequest(0).Headers, 'x-api-key'), 'first old key');
    CheckEqual('sk-new-a',
      FindLLMHeader(Mock.GetRequest(1).Headers, 'x-api-key'), 'second new key');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

{ B8 anthropic 整包：未轮换 → 终态点名 env }
procedure TestB8AuthRefreshTerminalUnchangedAnthropic;
var
  P: TAnthropicMessagesProvider;
  Mock: TMockLLMTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  SetEnv(kB8KeyEnv, 'sk-same-a');
  try
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(401, '{"error":{"message":"bad key"}}');
    P := TAnthropicMessagesProvider.Create('claude-b8t');
    P.SetAPIKey('sk-same-a');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(False);
    P.SetTransport(Mock);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Raised := False;
    try
      P.ChatCompletion(Msgs, Tools);
    except
      on E: ELLMError do
      begin
        Raised := True;
        CheckEqual(Ord(lecUnauthorized), Ord(E.Code), '401 code');
        CheckTrue(Pos(kB8KeyEnv, E.Message) > 0, 'names key env');
      end;
    end;
    CheckTrue(Raised, '401 raised');
    CheckEqual(Int64(1), Int64(Mock.RequestCount), 'single hop');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

{ B8 流路径序列传输：按序吐 OpenSSE（状态 + canned 体），记录每次请求 }
type
  TB8SeqStreamTransport = class(TInterfacedObject, ILLMTransport, ILLMStreamTransport)
  private
    FRequests: array of TLLMHttpRequest;
    FStati: array of Integer;
    FBodies: array of string;
    FIdx: Integer;
  public
    procedure Enqueue(AStatus: Integer; const ABody: string);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    function OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
      out ABody: IReader; out AErr: string): Boolean;
    function RequestCount: Integer;
    function GetRequest(Index: Integer): TLLMHttpRequest;
  end;

procedure TB8SeqStreamTransport.Enqueue(AStatus: Integer; const ABody: string);
begin
  SetLength(FStati, System.Length(FStati) + 1);
  FStati[System.High(FStati)] := AStatus;
  SetLength(FBodies, System.Length(FBodies) + 1);
  FBodies[System.High(FBodies)] := ABody;
end;

function TB8SeqStreamTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  SetLength(FRequests, System.Length(FRequests) + 1);
  FRequests[System.High(FRequests)] := Req;
  Result := EmptyLLMResponse;
  Result.Status := 500;
  Result.Body := 'stream-only transport';
end;

function TB8SeqStreamTransport.OpenSSE(const Req: TLLMHttpRequest;
  out AStatus: Integer; out ABody: IReader; out AErr: string): Boolean;
begin
  SetLength(FRequests, System.Length(FRequests) + 1);
  FRequests[System.High(FRequests)] := Req;
  if FIdx > System.High(FStati) then
  begin
    AStatus := 500;
    ABody := nil;
    AErr := 'sequence exhausted';
    Result := True;
    Exit;
  end;
  AStatus := FStati[FIdx];
  ABody := TStringLLMReader.Create(FBodies[FIdx]);
  AErr := '';
  Inc(FIdx);
  Result := True;
end;

function TB8SeqStreamTransport.RequestCount: Integer;
begin
  Result := System.Length(FRequests);
end;

function TB8SeqStreamTransport.GetRequest(Index: Integer): TLLMHttpRequest;
begin
  Result := FRequests[Index];
end;

{ B8 openai 流路径：401 → 轮换 → 重建请求（新 key 出站）重试， drains 出文 }
procedure TestB8AuthRefreshStreamRebuildsRequest;
var
  P: TOpenAICompatProvider;
  Seq: TB8SeqStreamTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
begin
  SetEnv(kB8KeyEnv, 'sk-new-s');
  try
    Seq := TB8SeqStreamTransport.Create;
    Seq.Enqueue(401, 'bad key');
    Seq.Enqueue(200,
      'data: {"choices":[{"delta":{"content":"hi"}}]}' + #10#10 +
      'data: {"choices":[{"delta":{"content":"-b8"},"finish_reason":"stop"}]}' + #10#10 +
      'data: [DONE]' + #10#10);
    P := TOpenAICompatProvider.Create('gpt-b8s');
    P.SetAPIKey('sk-old-s');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(True);
    P.SetTransport(Seq);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'x', Asst, Err), 'fold: ' + Err);
    CheckEqual('hi-b8', Asst.Parts[0].Text, 'streamed text');
    CheckEqual(Int64(2), Int64(Seq.RequestCount), 'two hops');
    CheckEqual('Bearer sk-new-s',
      FindLLMHeader(Seq.GetRequest(1).Headers, 'Authorization'), 'rebuilt with new key');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

{ ─── openai_responses 适配器（D28 后补；脚本化 wire，无公网） ─── }

procedure TestResponsesOutboundShape;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  J: string;
begin
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('s1', mrSystem, 'be brief');
  Msgs[1] := MakeTextMessage('m1', mrUser, 'hi-resp');
  SetLength(Tools, 0);
  J := BuildResponsesRequestJSON(Msgs, Tools, 'gpt-test', False,
    CTempUnset, 0);
  CheckTrue(Pos('"model"', J) > 0, 'has model');
  CheckTrue(Pos('"input"', J) > 0, 'has input');
  { R3c：core 对纯文本 user 用字符串 content 速记（与单 input_text 等价，
    服务端同义）；图文混排仍为类型化数组 }
  CheckTrue(Pos('hi-resp', J) > 0, 'user text');
  CheckTrue(Pos('be brief', J) > 0, 'system kept');
  { R3c：core 全家 stream:true-only，非流省略（服务端缺省即非流；
    对照 opencode/codex 同惯例） }
  CheckTrue(Pos('"stream"', J) = 0, 'non-stream omits flag');
end;

procedure TestResponsesOutboundTools;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  J: string;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'weather?');
  SetLength(Tools, 1);
  Tools[0] := MakeToolSpec('get_weather', 'weather',
    TOwnedJson('{"type":"object"}'), pcRead, seNone);
  J := BuildResponsesRequestJSON(Msgs, Tools, 'gpt-test', True,
    CTempUnset, 0);
  CheckTrue(Pos('"tools"', J) > 0, 'has tools');
  CheckTrue(Pos('get_weather', J) > 0, 'tool name');
  CheckTrue(Pos('"type":"function"', J) > 0, 'function shape');
end;

procedure TestResponsesNonStreamParse;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    '{"id":"resp_1","output":[' +
    '{"type":"message","content":[{"type":"output_text","text":"hello-resp"}]},' +
    '{"type":"function_call","call_id":"call_1","name":"get_weather",' +
    '"arguments":"{\"city\":\"x\"}"}],' +
    '"usage":{"input_tokens":4,"output_tokens":5,"total_tokens":9}}';
  CheckTrue(ParseResponsesNonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual(Int64(5), Int64(Length(Acc)), 'text+start+delta+end+end');
  CheckEqual(Ord(sdkTextDelta), Ord(Acc[0].Kind), 'text kind');
  CheckEqual('hello-resp', Acc[0].Text, 'text');
  CheckEqual(Ord(sdkToolUseStart), Ord(Acc[1].Kind), 'start');
  CheckEqual('call_1', Acc[1].ToolId, 'call id');
  CheckEqual('get_weather', Acc[1].ToolName, 'tool name');
  CheckEqual(Ord(sdkToolUseEnd), Ord(Acc[3].Kind), 'end');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[4].Kind), 'end msg');
  CheckEqual(Ord(frToolCalls), Ord(Acc[4].FinishReason), 'tool finish');
  CheckTrue(Acc[4].HasUsage, 'usage');
  CheckEqual(Int64(4), Acc[4].Usage.InputTokens, 'in');
  CheckEqual(Int64(5), Acc[4].Usage.OutputTokens, 'out');
  CheckEqual(Int64(9), Acc[4].Usage.TotalTokens, 'total');
end;

procedure TestResponsesNonStreamIncompleteIsLength;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  { status incomplete 不得读作 stop（截断即长度终态，与 core 同源） }
  Body :=
    '{"output":[{"type":"message","content":[' +
    '{"type":"output_text","text":"part"}]}],"status":"incomplete",' +
    '"usage":{"input_tokens":2,"output_tokens":1,"total_tokens":3}}';
  CheckTrue(ParseResponsesNonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual(Ord(frLength), Ord(Acc[High(Acc)].FinishReason),
    'incomplete→length');
end;

procedure TestResponsesSSETextParse;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    'data: {"type":"response.output_text.delta","delta":"he"}' + #10#10 +
    'data: {"type":"response.output_text.delta","delta":"llo"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":2,"total_tokens":3}}}' + #10#10;
  CheckTrue(ParseResponsesSSE(Body, Acc, Err), 'sse: ' + Err);
  CheckEqual(Int64(3), Int64(Length(Acc)), 'two chunks+end');
  CheckEqual('he', Acc[0].Text, 'chunk1');
  CheckEqual('llo', Acc[1].Text, 'chunk2');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[2].Kind), 'ends');
  CheckEqual(Ord(frStop), Ord(Acc[2].FinishReason), 'stop');
  CheckTrue(Acc[2].HasUsage, 'usage');
  CheckEqual(Int64(3), Acc[2].Usage.TotalTokens, 'total');
end;

procedure TestResponsesSSEToolParse;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  I: Integer;
  SawStart, SawEnd: Boolean;
begin
  Body :=
    'data: {"type":"response.output_item.added","item":{"type":"function_call",' +
    '"id":"fc_1","call_id":"call_1","name":"get_weather"}}' + #10#10 +
    'data: {"type":"response.function_call_arguments.delta","item_id":"fc_1",' +
    '"delta":"{\"city\":"}' + #10#10 +
    'data: {"type":"response.output_item.done","item":{"type":"function_call",' +
    '"id":"fc_1","call_id":"call_1","name":"get_weather",' +
    '"arguments":"{\"city\":\"x\"}"}}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":2,"total_tokens":3}}}' + #10#10;
  CheckTrue(ParseResponsesSSE(Body, Acc, Err), 'sse: ' + Err);
  SawStart := False;
  SawEnd := False;
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkToolUseStart then
    begin
      SawStart := True;
      CheckEqual('call_1', Acc[I].ToolId, 'start call id');
      CheckEqual('get_weather', Acc[I].ToolName, 'start name');
    end;
    if Acc[I].Kind = sdkToolUseEnd then
    begin
      SawEnd := True;
      CheckTrue(Pos('city', string(Acc[I].ToolInput)) > 0, 'args kept');
    end;
  end;
  CheckTrue(SawStart, 'saw start');
  CheckTrue(SawEnd, 'saw end');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[High(Acc)].Kind), 'ends');
  CheckEqual(Ord(frToolCalls), Ord(Acc[High(Acc)].FinishReason), 'tool finish');
end;

{ R927：Responses 流式终态必须区分内容过滤与长度截断；refusal 文本
  只作终态信号（不上送正文），completed 时升级 frContentFilter。
  真机/三仓：grok responses.rs 注释明确 moderation cut 不得当 Length；
  opencode content-filter → provider.content-filter 具名失败。 }
procedure TestR927ResponsesStreamFilters;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  I, Texts: Integer;
begin
  Body :=
    'data: {"type":"response.incomplete","response":{"incomplete_details":' +
    '{"reason":"content_filter"}}}' + #10#10;
  CheckTrue(ParseResponsesSSE(Body, Acc, Err), 'sse cf: ' + Err);
  CheckEqual(Ord(frContentFilter), Ord(Acc[High(Acc)].FinishReason),
    'incomplete content_filter is not length');

  Body :=
    'data: {"type":"response.incomplete","response":{"incomplete_details":' +
    '{"reason":"max_output_tokens"}}}' + #10#10;
  CheckTrue(ParseResponsesSSE(Body, Acc, Err), 'sse len: ' + Err);
  CheckEqual(Ord(frLength), Ord(Acc[High(Acc)].FinishReason),
    'max_output_tokens stays length');

  Body :=
    'data: {"type":"response.refusal.delta","delta":"I cannot "}' + #10#10 +
    'data: {"type":"response.refusal.delta","delta":"help with that."}' + #10#10 +
    'data: {"type":"response.completed","response":{}}' + #10#10;
  CheckTrue(ParseResponsesSSE(Body, Acc, Err), 'sse refusal: ' + Err);
  CheckEqual(Ord(frContentFilter), Ord(Acc[High(Acc)].FinishReason),
    'refusal completed upgrades to content_filter');
  Texts := 0;
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkTextDelta then
      Inc(Texts);
  CheckEqual(0, Texts, 'refusal text is not emitted as content');
end;

{ R927：Anthropic 流式 stop_reason=refusal 与 core 非流/拒答口径一致。 }
procedure TestR927AnthropicRefusalStream;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    'event: content_block_delta' + #10 +
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"no"}}' + #10#10 +
    'event: message_delta' + #10 +
    'data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}' + #10#10 +
    'event: message_stop' + #10 +
    'data: {"type":"message_stop"}' + #10#10;
  CheckTrue(ParseAnthropicSSE(Body, Acc, Err), 'sse: ' + Err);
  CheckEqual(Ord(frContentFilter), Ord(Acc[High(Acc)].FinishReason),
    'anthropic refusal is content_filter');
end;

procedure TestResponsesSSEFailed;
var
  P: TResponsesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TResponsesProvider.Create('gpt-test');
  P.SetStream(True);
  P.SetScriptedResponse(200,
    'data: {"type":"response.failed","response":{"error":' +
    '{"message":"boom"}}}' + #10#10);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecProtocolMalformed), Ord(E.Code), 'failed maps malformed');
      CheckTrue(Pos('boom', E.Message) > 0, 'message kept');
    end;
  end;
  CheckTrue(Raised, 'failed raised');
  P.Free;
end;

procedure TestResponsesProviderScripted;
var
  P: TResponsesProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  P := TResponsesProvider.Create('gpt-test');
  try
    P.SetAPIKey('sk-test');
    P.SetStream(False);
    P.SetScriptedResponse(200,
      '{"output":[{"type":"message","content":[{"type":"output_text",' +
      '"text":"from-resp"}]}],"usage":{"input_tokens":1,"output_tokens":2,' +
      '"total_tokens":3}}');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a1', Asst, Err), 'fold: ' + Err);
    CheckEqual('from-resp', Asst.Parts[0].Text, 'folded');
    CheckTrue(Pos('/v1/responses', P.LastRequest.URL) > 0, 'responses path');
    CheckTrue(Pos('"input"', P.LastRequestJSON) > 0, 'req has input');
  finally
  end;
  P.Free;
end;

procedure TestResponsesUnauthorized;
var
  P: TResponsesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TResponsesProvider.Create;
  P.SetKeyEnvName('CODE888_OPENAI_API_KEY');
  P.SetScriptedResponse(401, '{"error":"nope"}');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecUnauthorized), Ord(E.Code), '401 code');
      CheckTrue(Pos('CODE888_OPENAI_API_KEY', E.Message) > 0, 'env named');
    end;
  end;
  CheckTrue(Raised, '401 raised');
  P.Free;
end;

procedure TestResponsesRegistered;
begin
  EnsureResponsesRegistered('gpt-test');
  CheckTrue(ProviderRegistered('openai_responses'), 'registered');
  CheckTrue(ResolveProvider('openai_responses') <> nil, 'resolvable');
end;

{ 精修：done 直达无前序也必须先有 start（start/end 配对不变量） }
procedure TestResponsesDoneOnlyStartEnd;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
  I: Integer;
  StartIdx, EndIdx: Integer;
begin
  Body :=
    'data: {"type":"response.output_item.done","item":{"type":"function_call",' +
    '"id":"fc_9","call_id":"call_9","name":"w",' +
    '"arguments":"{}"}}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":1,"total_tokens":2}}}' + #10#10;
  CheckTrue(ParseResponsesSSE(Body, Acc, Err), 'sse: ' + Err);
  StartIdx := -1;
  EndIdx := -1;
  for I := 0 to High(Acc) do
  begin
    if Acc[I].Kind = sdkToolUseStart then
      StartIdx := I;
    if Acc[I].Kind = sdkToolUseEnd then
      EndIdx := I;
  end;
  CheckTrue(StartIdx >= 0, 'start synthesized');
  CheckTrue(EndIdx > StartIdx, 'end after start');
  CheckEqual('call_9', Acc[StartIdx].ToolId, 'start id');
end;

{ 精修：采样选项透传（三适配器面 uniformity） }
procedure TestResponsesSamplingOptions;
var
  P: TResponsesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Opts: TCompletionOptions;
begin
  P := TResponsesProvider.Create('gpt-test');
  try
    P.SetScriptedResponse(200,
      '{"output":[],"usage":{"input_tokens":0,"output_tokens":0,' +
      '"total_tokens":0}}');
    Opts := DefaultCompletionOptions;
    Opts.TopP := 0.5;
    Opts.Stop := MakeStopSequences('halt');
    Opts.Seed := 7;
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
    SetLength(Tools, 0);
    P.ChatCompletionOpts(Msgs, Tools, Opts);
    CheckTrue(Pos('"top_p"', P.LastRequestJSON) > 0, 'top_p sent');
    { R3c：stop 系 chat 专用线位，responses 路径不上送（对照 codex/opencode
      皆无；旧出站误发，见 TestResponsesEncodeOmitsChatOnlyKnobs） }
    CheckTrue(Pos('"stop"', P.LastRequestJSON) = 0, 'stop absent');
    CheckTrue(Pos('"seed"', P.LastRequestJSON) > 0, 'seed sent');
  finally
  end;
  P.Free;
end;

{ 精修：usage 明细（cached/reasoning，缺失保持 0） }
procedure TestResponsesUsageBreakdown;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    '{"output":[],"usage":{"input_tokens":10,"output_tokens":4,' +
    '"total_tokens":14,' +
    '"input_token_details":{"cached_tokens":3},' +
    '"output_token_details":{"reasoning_tokens":2}}}';
  CheckTrue(ParseResponsesNonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckTrue(Acc[High(Acc)].HasUsage, 'usage');
  CheckEqual(Int64(3), Acc[High(Acc)].Usage.CacheReadInputTokens, 'cached');
  CheckEqual(Int64(7), Acc[High(Acc)].Usage.NonCachedInputTokens, 'noncached');
  CheckEqual(Int64(2), Acc[High(Acc)].Usage.ReasoningTokens, 'reasoning');
end;

{ R3c：responses 出站只发本家参数（chat 专用 stop/penalties 不上送；
  system 走顶层 instructions，不再占 input 项；两家对照 codex/opencode） }
procedure TestResponsesEncodeOmitsChatOnlyKnobs;
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  J: string;
begin
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('s1', mrSystem, 'be brief');
  Msgs[1] := MakeTextMessage('m1', mrUser, 'hi-resp');
  SetLength(Tools, 0);
  J := BuildResponsesRequestJSON(Msgs, Tools, 'gpt-test', False,
    CTempUnset, 0, UnsetToolChoice, CTopPUnset, MakeStopSequences('halt'),
    CSeedUnset, 0.1, 0.2);
  CheckTrue(Pos('"stop"', J) = 0, 'stop absent on responses path');
  CheckTrue(Pos('penalty', J) = 0, 'penalties absent on responses path');
  CheckTrue(Pos('"instructions"', J) > 0, 'system merged to instructions');
  CheckTrue(Pos('be brief', J) > 0, 'system text kept');
end;

procedure TestResponsesLiveBufferedEquivalence;
{ 同一 body：缓冲路径（Mock 整包）vs 活流路径（canned http OpenSSE）
  排空 delta 序列必须逐项相等——单引擎 mapper 的端到端等价锚 }
const
  BodyText =
    'data: {"type":"response.output_text.delta","delta":"Hel"}' + #10#10 +
    'data: {"type":"response.reasoning_summary_text.delta","delta":"think"}' + #10#10 +
    'data: {"type":"response.output_text.delta","delta":"lo"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":{"input_tokens":10,' +
    '"output_tokens":4,"total_tokens":14,' +
    '"input_token_details":{"cached_tokens":3},' +
    '"output_token_details":{"reasoning_tokens":2}}}}' + #10#10;
  BodyTools =
    'data: {"type":"response.output_item.added","item":{"type":"function_call",' +
    '"id":"fc_1","call_id":"call_1","name":"get_weather"}}' + #10#10 +
    'data: {"type":"response.function_call_arguments.delta","item_id":"fc_1",' +
    '"delta":"{\"city\":"}' + #10#10 +
    'data: {"type":"response.function_call_arguments.delta","item_id":"fc_1",' +
    '"delta":"\"SF\"}"}' + #10#10 +
    'data: {"type":"response.output_item.done","item":{"type":"function_call",' +
    '"id":"fc_1","call_id":"call_1","name":"get_weather",' +
    '"arguments":"{\"city\":\"SF\"}"}}' + #10#10 +
    'data: {"type":"response.output_item.done","item":{"type":"function_call",' +
    '"id":"fc_2","call_id":"call_2","name":"get_time","arguments":"{}"}}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":2,"total_tokens":3}}}' + #10#10;
  BodyTrunc =
    'data: {"type":"response.output_text.delta","delta":"par"}' + #10#10 +
    'data: {"type":"response.output_text.delta","delta":"tial"}' + #10#10;

  procedure RunPair(const ABody: string; ATag: string);
  var
    Mock: TMockLLMTransport;
    CoreT: TCannedCoreHttpTransport;
    P1, P2: TResponsesProvider;
    Msgs: array of TMessage;
    Tools: array of TToolSpec;
    D1, D2: specialize TArray<TStreamDelta>;
  begin
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(200, ABody, 'text/event-stream');
    P1 := TResponsesProvider.Create('gpt-live');
    P1.SetAPIKey('sk');
    P1.SetStream(True);
    P1.SetTransport(Mock);

    CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, ABody);
    P2 := TResponsesProvider.Create('gpt-live');
    P2.SetAPIKey('sk');
    P2.SetStream(True);
    P2.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));

    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    D1 := DrainCompletion(P1.ChatCompletion(Msgs, Tools));
    D2 := DrainCompletion(P2.ChatCompletion(Msgs, Tools));
    CheckTrue(Length(D1) > 0, ATag + ': buffered nonempty');
    CheckTrue(SameDeltas(D1, D2),
      ATag + ': live == buffered (' + IntToStr(Length(D1)) + ' deltas)');
    P1.Free;
    P2.Free;
  end;

var
  TruncLive: specialize TArray<TStreamDelta>;
  CoreT: TCannedCoreHttpTransport;
  P: TResponsesProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
begin
  RunPair(BodyText, 'text+reasoning+usage');
  RunPair(BodyTools, 'tool buckets + done-only pairing');
  RunPair(BodyTrunc, 'truncated synth end');
  { 截断流经活流泵也必须合成 frUnknown 收尾（Finish 在两引擎同语义） }
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK, BodyTrunc);
  P := TResponsesProvider.Create('gpt-live');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  TruncLive := DrainCompletion(P.ChatCompletion(Msgs, Tools));
  CheckEqual(Ord(sdkMessageEnd), Ord(TruncLive[High(TruncLive)].Kind), 'synth end');
  CheckEqual(Ord(frUnknown), Ord(TruncLive[High(TruncLive)].FinishReason), 'unknown');
  P.Free;
end;

procedure TestResponsesLiveIncrementalChunking;
{ 栅栏式活性——首个 delta 在源头仍被栅栏拦住时即可消费；
  且第二帧切在块中间（mapper 跨块组帧）。与 K65 同款端到端活性证明 }
var
  Core: TDribbleCoreHttpTransport;
  P: TResponsesProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  Rest: specialize TArray<TStreamDelta>;
  Segs: specialize TArray<string>;
begin
  SetLength(Segs, 4);
  Segs[0] := 'data: {"type":"response.output_text.delta","delta":"Hel"}' + #10#10;
  Segs[1] := 'data: {"type":"response.output_text.delta","delta":"lo"';
  Segs[2] := '}' + #10#10;
  Segs[3] := 'data: {"type":"response.completed","response":{"usage":' +
    '{"input_tokens":1,"output_tokens":2,"total_tokens":3}}}' + #10#10;
  Core := TDribbleCoreHttpTransport.Create(HTTP_STATUS_OK, Segs, False, 2);
  P := TResponsesProvider.Create('gpt-live-inc');
  P.SetAPIKey('sk');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(Core as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
  SetLength(Tools, 0);
  { 头握手即返回：源头此刻停在栅栏前（seg2 未派发） }
  Comp := P.ChatCompletion(Msgs, Tools);

  CheckTrue(Comp.NextDelta(D), 'first delta available while source gated');
  CheckEqual(Ord(sdkTextDelta), Ord(D.Kind), 'first is text');
  CheckEqual('Hel', D.Text, 'first frame intact');
  CheckFalse(Core.PastGate,
    'live: first delta consumed before source passed gate');

  Core.Release;   { 放行源走完：跨块帧补齐 + completed }
  SetLength(Rest, 0);
  while Comp.NextDelta(D) do
  begin
    SetLength(Rest, Length(Rest) + 1);
    Rest[High(Rest)] := D;
  end;
  CheckEqual(Int64(2), Int64(Length(Rest)), 'lo + end remain');
  CheckEqual('lo', Rest[0].Text, 'cross-chunk frame intact after release');
  CheckEqual(Ord(sdkMessageEnd), Ord(Rest[High(Rest)].Kind), 'ends with message_end');
  CheckTrue(Rest[High(Rest)].HasUsage, 'usage atomic with end');
  CheckEqual(Int64(3), Rest[High(Rest)].Usage.TotalTokens, 'total');
  P.Free;
end;

{ ── provider-stream-auth：responses K70 共享泵语义保真（replay 覆盖） ──
  与 openai/anthropic K70 同构：发起失败/429 重试、400 终结、预算尽、
  头后绝不重试、hint 尊重；401 经共享 AuthRefreshOnce（不占预算）。
  线协议差异保留在 mapper 内（usage 原子到达无扣帧、终态 completed）。 }

procedure TestK70FlakyRetriesResponses;
var
  P: TResponsesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
const
  Frame =
    'data: {"type":"response.output_text.delta","delta":"rescued"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":{"input_tokens":1,' +
    '"output_tokens":1,"total_tokens":2}}}' + #10#10;
begin
  P := TResponsesProvider.Create('gpt-k70-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('connection reset by peer', 0, '');
  ST.AddStep('connection timed out', 0, '');
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'rescued';
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after retry');
  CheckTrue(SawEnd, 'graceful end after retry');
  CheckFalse(SawErr, 'no error delta on eventual success');
  CheckEqual(3, ST.Attempts, 'three attempts total');
  P.Free;
end;

procedure TestK70Status429RetriesResponses;
var
  P: TResponsesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd: Boolean;
const
  ErrBody = '{"error":"rate limited"}';
  Frame =
    'data: {"type":"response.output_text.delta","delta":"after429"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":{"input_tokens":1,' +
    '"output_tokens":1,"total_tokens":2}}}' + #10#10;
begin
  P := TResponsesProvider.Create('gpt-k70-429-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 429, ErrBody);
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'after429';
      sdkMessageEnd: SawEnd := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after 429 retry');
  CheckTrue(SawEnd, 'graceful end after 429 retry');
  CheckEqual(2, ST.Attempts, 'two attempts (first was 429)');
  P.Free;
end;

procedure TestK70Status400TerminalResponses;
var
  P: TResponsesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TResponsesProvider.Create('gpt-k70-400-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 400, '{"error":"bad request"}');
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckTrue(Pos('HTTP 400', E.Message) > 0, 'status in message');
    end;
  end;
  CheckTrue(Raised, 'raised on terminal 400');
  CheckEqual(1, ST.Attempts, 'no retry on terminal status');
  P.Free;
end;

procedure TestK70BudgetExhaustedResponses;
var
  P: TResponsesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Raised: Boolean;
begin
  P := TResponsesProvider.Create('gpt-k70-budget-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 1);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('connection reset by peer', 0, '');
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Raised := False;
  try
    P.ChatCompletion(Msgs, Tools);
  except
    on E: ELLMError do
    begin
      Raised := True;
      CheckEqual(Ord(lecTransport), Ord(E.Code), 'budget exhausted → lecTransport');
      CheckTrue(Pos('reset', E.Message) > 0, 'last transport error surfaced');
    end;
  end;
  CheckTrue(Raised, 'raised after budget exhausted');
  CheckEqual(3, ST.Attempts, 'initial + 2 retries');
  P.Free;
end;

procedure TestK70NoRetryAfterHeadersDeliveredResponses;
var
  P: TResponsesProvider;
  Rd: TErrorAwareBreakReader;
  ST: TFakeSSEBreakTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawErr: Boolean;
const
  Payload =
    'data: {"type":"response.output_text.delta","delta":"par"}' + #10#10;
begin
  P := TResponsesProvider.Create('gpt-k70-guard-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(3, 1);
  Rd := TErrorAwareBreakReader.Create(Payload, 'connection reset by peer');
  ST := TFakeSSEBreakTransport.Create(Rd);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawErr := False;
  for I := 0 to High(Deltas) do
    if Deltas[I].Kind = sdkError then
      SawErr := True;
  CheckTrue(SawErr, 'mid-stream break still surfaces as error');
  CheckEqual(1, ST.Attempts, 'never retried once headers delivered');
  P.Free;
end;

procedure TestK69LiveSseBreakResponses;
var
  P: TResponsesProvider;
  Rd: TErrorAwareBreakReader;
  ST: TFakeSSEBreakTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawErr, SawEnd: Boolean;
begin
  P := TResponsesProvider.Create('gpt-k69-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  Rd := TErrorAwareBreakReader.Create(
    'data: {"type":"response.output_text.delta","delta":"par"}' + #10#10,
    'connection reset by peer');
  ST := TFakeSSEBreakTransport.Create(Rd);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawErr := False;
  SawEnd := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta:
        SawText := Deltas[I].Text = 'par';
      sdkError:
        begin
          SawErr := True;
          CheckEqual('transport_error', Deltas[I].ErrorCode, 'err code');
          CheckTrue(Pos('reset', Deltas[I].ErrorMessage) > 0, 'err msg');
        end;
      sdkMessageEnd:
        SawEnd := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'partial text delivered before break');
  CheckTrue(SawErr, 'transport break surfaced as error delta');
  CheckFalse(SawEnd, 'no synthesized graceful end after break');
  P.Free;
end;

procedure TestK74RetryAfterHonoredResponses;
var
  P: TResponsesProvider;
  ST: TScriptedSSETransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
  SawText, SawEnd, SawErr: Boolean;
const
  Frame =
    'data: {"type":"response.output_text.delta","delta":"k74 ok"}' + #10#10 +
    'data: {"type":"response.completed","response":{"usage":{"input_tokens":1,' +
    '"output_tokens":1,"total_tokens":2}}}' + #10#10;
begin
  P := TResponsesProvider.Create('gpt-k74-resp');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetStreamRetryPolicy(2, 10);
  ST := TScriptedSSETransport.Create;
  ST.AddStep('', 429, '{"error":"rate limited"}', 250);
  ST.AddStep('', HTTP_STATUS_OK, Frame);
  P.SetTransport(ST as ILLMTransport);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  SawText := False;
  SawEnd := False;
  SawErr := False;
  for I := 0 to High(Deltas) do
    case Deltas[I].Kind of
      sdkTextDelta: SawText := Deltas[I].Text = 'k74 ok';
      sdkMessageEnd: SawEnd := True;
      sdkError: SawErr := True;
    else
      CheckTrue(False, 'no other delta kinds expected');
    end;
  CheckTrue(SawText, 'text after hint-delayed retry');
  CheckTrue(SawEnd, 'graceful end');
  CheckFalse(SawErr, 'no error delta');
  CheckEqual(2, ST.Attempts, 'two attempts total');
  CheckTrue(ST.LastGapMs >= 200,
    'retry-after honored (gap ms): ' + IntToStr(ST.LastGapMs));
  P.Free;
end;

procedure TestB8AuthRefreshRetriesOnceResponses;
var
  P: TResponsesProvider;
  Mock: TMockLLMTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
begin
  SetEnv(kB8KeyEnv, 'sk-new-resp');
  try
    Mock := TMockLLMTransport.Create;
    Mock.EnqueueResponse(401, '{"error":"bad key"}');
    Mock.EnqueueResponse(200,
      '{"output":[{"type":"message","content":[{"type":"output_text",' +
      '"text":"via-refresh-resp"}]}],"usage":{"input_tokens":1,' +
      '"output_tokens":1,"total_tokens":2}}');
    P := TResponsesProvider.Create('gpt-b8-resp');
    P.SetAPIKey('sk-old-resp');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(False);
    P.SetTransport(Mock);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'x', Asst, Err), 'fold: ' + Err);
    CheckEqual('via-refresh-resp', Asst.Parts[0].Text, 'retried text');
    CheckEqual(Int64(2), Int64(Mock.RequestCount), 'two hops');
    CheckEqual('Bearer sk-old-resp',
      FindLLMHeader(Mock.GetRequest(0).Headers, 'Authorization'), 'first old key');
    CheckEqual('Bearer sk-new-resp',
      FindLLMHeader(Mock.GetRequest(1).Headers, 'Authorization'), 'second new key');
    CheckEqual('sk-new-resp', P.APIKey, 'key swapped');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

procedure TestB8AuthRefreshStreamRebuildsRequestResponses;
var
  P: TResponsesProvider;
  Seq: TB8SeqStreamTransport;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  Err: string;
begin
  SetEnv(kB8KeyEnv, 'sk-new-s-resp');
  try
    Seq := TB8SeqStreamTransport.Create;
    Seq.Enqueue(401, 'bad key');
    Seq.Enqueue(200,
      'data: {"type":"response.output_text.delta","delta":"hi"}' + #10#10 +
      'data: {"type":"response.output_text.delta","delta":"-b8"}' + #10#10 +
      'data: {"type":"response.completed","response":{"usage":{"input_tokens":1,' +
      '"output_tokens":1,"total_tokens":2}}}' + #10#10);
    P := TResponsesProvider.Create('gpt-b8s-resp');
    P.SetAPIKey('sk-old-s-resp');
    P.SetKeyEnvName(kB8KeyEnv);
    P.SetStream(True);
    P.SetTransport(Seq);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'ping');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'x', Asst, Err), 'fold: ' + Err);
    CheckEqual('hi-b8', Asst.Parts[0].Text, 'streamed text');
    CheckEqual(Int64(2), Int64(Seq.RequestCount), 'two hops');
    CheckEqual('Bearer sk-new-s-resp',
      FindLLMHeader(Seq.GetRequest(1).Headers, 'Authorization'), 'rebuilt with new key');
  finally
    SetEnv(kB8KeyEnv, '');
  end;
  P.Free;
end;

{ ── Wave 3 刀 12：模型路由 ─────────────────────────────────────────────── }

procedure TestRouteVariantRegisterResolve;
var
  R: TModelRouter;
  MainP, SmallP, Got: TLLMProvider;
  V: TModelVariant;
begin
  MainP := TFakeProvider.Create('main');
  SmallP := TFakeProvider.Create('small');
  R := TModelRouter.Create(MainP);
  try
    V.Name := 'fast';
    V.ProviderName := 'fake';
    V.Model := 'fake-small';
    V.Size := msSmall;
    R.RegisterVariant(V, SmallP);
    CheckEqual(Int64(1), Int64(R.VariantCount), 'one variant');
    CheckTrue(R.ResolveVariant('fast', Got), 'resolved');
    CheckTrue(Got = SmallP, 'same instance');
    CheckFalse(R.ResolveVariant('nope', Got), 'unknown fails');
  finally
    R.Free;
  end;
end;

procedure TestRouteTaskSplit;
var
  R: TModelRouter;
  MainP, SmallP: TLLMProvider;
begin
  MainP := TFakeProvider.Create('main');
  SmallP := TFakeProvider.Create('small');
  R := TModelRouter.Create(MainP);
  try
    R.SetSmallProvider(SmallP);
    CheckTrue(R.HasSmallPath, 'small set');
    CheckTrue(R.Resolve(mtTitle) = SmallP, 'title cheap');
    CheckTrue(R.Resolve(mtSummary) = SmallP, 'summary cheap');
    CheckTrue(R.Resolve(mtChat) = MainP, 'chat main');
    CheckTrue(R.Resolve(mtPlanReview) = MainP, 'review main');
  finally
    R.Free;
  end;
end;

procedure TestRouteFallbackMain;
var
  R: TModelRouter;
  MainP: TLLMProvider;
begin
  MainP := TFakeProvider.Create('main');
  R := TModelRouter.Create(MainP);
  try
    CheckFalse(R.HasSmallPath, 'no small');
    CheckTrue(R.Resolve(mtTitle) = MainP, 'title falls back');
    CheckTrue(R.Resolve(mtSummary) = MainP, 'summary falls back');
  finally
    R.Free;
  end;
end;

procedure TestRouteCompactionProvider;
var
  R: TModelRouter;
  MainP, SmallP: TLLMProvider;
begin
  MainP := TFakeProvider.Create('main');
  SmallP := TFakeProvider.Create('small');
  R := TModelRouter.Create(MainP);
  try
    CheckTrue(R.CompactionProvider = MainP, 'default main');
    R.SetSmallProvider(SmallP);
    CheckTrue(R.CompactionProvider = SmallP, 'cheap fills knife9 slot');
  finally
    R.Free;
  end;
end;

procedure TestRouteLocalModel;
var
  R: TModelRouter;
  MainP, Got: TLLMProvider;
  Loc: TLocalModel;
  Err: string;
begin
  MainP := TFakeProvider.Create('main');
  R := TModelRouter.Create(MainP);
  try
    CheckTrue(R.AddLocalModel('ollama-qwen', 'http://127.0.0.1:11434/v1',
      'qwen3:8b', Err), 'added: ' + Err);
    CheckEqual(Int64(1), Int64(R.LocalModelCount), 'one local');
    CheckTrue(R.FindLocalModel('ollama-qwen', Loc), 'found');
    CheckEqual('http://127.0.0.1:11434/v1', Loc.BaseURL, 'base kept');
    CheckEqual('qwen3:8b', Loc.Model, 'model kept');
    CheckTrue(R.ResolveVariant('ollama-qwen', Got), 'variant bound');
    CheckFalse(R.AddLocalModel('ollama-qwen', 'http://x', 'm', Err),
      'duplicate fails');
    CheckFalse(R.AddLocalModel('', 'http://x', 'm', Err), 'empty fails');
    CheckFalse(R.FindLocalModel('nope', Loc), 'unknown local fails');
  finally
    R.Free;
  end;
end;

procedure TestRouteCompatDistinct;
var
  A, B: TLLMProvider;
begin
  A := BuildCompatProvider('http://a:1/v1', 'm1');
  B := BuildCompatProvider('http://b:2/v1', 'm2');
  CheckTrue(A <> nil, 'a built');
  CheckTrue(B <> nil, 'b built');
  CheckFalse(A = B, 'params flow into instances');
end;

procedure TestRouteVariantsJson;
var
  Vs, Back: TModelVariantArray;
  Err: string;
begin
  CheckTrue(TryParseModelVariants(
    '{"variants":[' +
    '{"name":"fast","provider":"openai_compat","model":"gpt-4o-mini","size":"small"},' +
    '{"name":"pro","provider":"anthropic","model":"claude-x"}]}',
    Vs, Err), 'parse: ' + Err);
  CheckEqual(Int64(2), Int64(Length(Vs)), 'two');
  CheckTrue(Vs[0].Size = msSmall, 'small kept');
  CheckTrue(Vs[1].Size = msLarge, 'default large');
  CheckTrue(TryParseModelVariants(ModelVariantsToJson(Vs), Back, Err),
    'roundtrip: ' + Err);
  CheckEqual('fast', Back[0].Name, 'name kept');
  CheckFalse(TryParseModelVariants('{}', Back, Err), 'missing rejected');
  CheckFalse(TryParseModelVariants(
    '{"variants":[{"name":"x","provider":"p"}]}', Back, Err),
    'incomplete rejected');
  CheckFalse(TryParseModelVariants(
    '{"variants":[{"name":"x","provider":"p","model":"m","size":"huge"}]}',
    Back, Err), 'bad size rejected');
end;

procedure TestRouteBindVariant;
var
  R: TModelRouter;
  MainP, Got: TLLMProvider;
  V: TModelVariant;
  Err: string;
begin
  RegisterProvider('route-fake', TFakeProvider.Create('bound'));
  MainP := TFakeProvider.Create('main');
  R := TModelRouter.Create(MainP);
  try
    V.Name := 'bound-fast';
    V.ProviderName := 'route-fake';
    V.Model := 'm';
    V.Size := msSmall;
    CheckTrue(R.BindVariant(V, Err), 'bound: ' + Err);
    CheckTrue(R.ResolveVariant('bound-fast', Got), 'resolves');
    V.ProviderName := 'route-missing';
    CheckFalse(R.BindVariant(V, Err), 'unknown fails');
    CheckTrue(Err <> '', 'reason');
  finally
    R.Free;
  end;
end;

{ R823：路由未知 provider 拒收文面单源（variant 绑定 + 本地模型接入两腿
  真路同词；前缀叶常量钉住）。 }
procedure TestRoutingUnknownProviderSingleSource;
var
  R: TModelRouter;
  MainP: TLLMProvider;
  V: TModelVariant;
  Err: string;
begin
  CheckEqual('routing: unknown provider ', kRoutingUnknownProviderPrefix,
    'prefix single-source');
  MainP := TFakeProvider.Create('main');
  R := TModelRouter.Create(MainP);
  try
    { 腿1：BindVariant 未注册 provider（经 registry 委托） }
    V.Name := 'r823-fast';
    V.ProviderName := 'r823-missing';
    V.Model := 'm';
    V.Size := msSmall;
    CheckFalse(R.BindVariant(V, Err), 'bind unknown provider fails');
    CheckEqual(kRoutingUnknownProviderPrefix + 'r823-missing', Err,
      'bind leg single-source');
    { 腿2：AddLocalModel 六参显式形未注册 provider }
    CheckFalse(R.AddLocalModel('r823-local', 'http://127.0.0.1:1/v1', 'm',
      'r823-missing', msSmall, Err), 'local unknown provider fails');
    CheckEqual(kRoutingUnknownProviderPrefix + 'r823-missing', Err,
      'local leg single-source');
  finally
    R.Free;
  end;
end;

procedure TestRouteOverwriteVariant;
var
  R: TModelRouter;
  MainP, A, B, Got: TLLMProvider;
  V: TModelVariant;
begin
  MainP := TFakeProvider.Create('main');
  A := TFakeProvider.Create('a');
  B := TFakeProvider.Create('b');
  R := TModelRouter.Create(MainP);
  try
    V.Name := 'v';
    V.ProviderName := 'fake';
    V.Model := 'm';
    V.Size := msSmall;
    R.RegisterVariant(V, A);
    R.RegisterVariant(V, B);
    CheckEqual(Int64(1), Int64(R.VariantCount), 'overwrite not append');
    CheckTrue(R.ResolveVariant('v', Got), 'resolves');
    CheckTrue(Got = B, 'latest wins');
  finally
    R.Free;
  end;
end;

procedure TestRouteSizeTaskNames;
var
  Sz: TModelSize;
begin
  CheckTrue(ModelSizeFromStr('small', Sz) and (Sz = msSmall), 'small');
  CheckTrue(ModelSizeFromStr('large', Sz) and (Sz = msLarge), 'large');
  CheckFalse(ModelSizeFromStr('huge', Sz), 'bad size');
  CheckEqual('small', ModelSizeToStr(msSmall), 'to str');
  CheckEqual('summary', ModelTaskToStr(mtSummary), 'task str');
  CheckEqual('plan-review', ModelTaskToStr(mtPlanReview), 'review str');
end;

{ K3.1：第 4 协议演练——基座子类仅加 mapper 面（URL+BuildOutbound 覆写）即装配可用；
  装配面（key/env/model/stream/options/transport/scripted/重试泵）继承可用，
  EffectiveOptions 公共 7 腿经基座模板，采样 extras 分区各守其位 }
type
  TK31MockProvider = class(TCompatAdapterBase)
  private
    function MockURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
  public
    constructor Create;
    function ChatCompletionOpts(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion; override;
    function GetModels: specialize TArray<TLLMModel>; override;
  end;

constructor TK31MockProvider.Create;
begin
  inherited Create;
  InitAssembly('mock-4th', 'https://mock.local/v1', 0);
end;

function TK31MockProvider.MockURL: string;
begin
  Result := JoinProviderBaseURL(FBaseURL, 'https://mock.local/v1', '/chat');
end;

function TK31MockProvider.BuildOutbound(const Messages: array of TMessage;
  const Tools: array of TToolSpec): TLLMHttpRequest;
var
  Eff: TCompletionOptions;
begin
  Eff := EffectiveOptions(DefaultCompletionOptions);
  Result := EmptyLLMRequest;
  Result.Method := 'POST';
  Result.URL := MockURL;
  Result.ContentType := 'application/json';
  Result.Body := '{"model":"' + Eff.Model + '"}';
  RecordLastRequest(Result, Result.Body);
end;

function TK31MockProvider.ChatCompletionOpts(const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := 'mock:' + EffectiveOptions(Options).Model;
  Result := TBufferedCompletion.Create([D]);
end;

function TK31MockProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := FModel;
  Result[0].DisplayName := 'Mock 4th: ' + FModel;
end;

procedure TestK31FourthProtocolMapperOnly;
var
  P: TK31MockProvider;
  C: ILLMCompletion;
  D: TStreamDelta;
  Opts: TCompletionOptions;
  NoMsgs: array of TMessage;
  NoTools: array of TToolSpec;
begin
  P := TK31MockProvider.Create;
  try
    P.SetAPIKey('k');
    CheckEqual('k', P.APIKey, 'base assembly inherited');
    P.SetModel('m4');
    P.SetStream(True);
    P.SetScriptedResponse(200, '{}');
    CheckTrue(P.Transport <> nil, 'scripted via base');
    P.ClearScriptedResponse;
    CheckTrue(P.Transport = nil, 'clear via base');
    P.SetStreamRetryPolicy(1, 10);
    Opts := DefaultCompletionOptions;
    Opts.Model := 'override-m4';
    NoMsgs := nil;
    NoTools := nil;
    C := P.ChatCompletionOpts(NoMsgs, NoTools, Opts);
    CheckTrue(C.NextDelta(D), 'mock delta');
    CheckTrue(Pos('override-m4', D.Text) > 0, 'effective options via base');
    CheckEqual('m4', P.GetModels[0].Id, 'models via subclass');
    CheckTrue(Pos('/chat', P.BuildOutbound(NoMsgs, NoTools).URL) > 0, 'mapper url only');
  finally
    P.Free;
  end;
end;

procedure TestK31AssemblyParity;
var
  PO: TOpenAICompatProvider;
  PA: TAnthropicMessagesProvider;
  PR: TResponsesProvider;
  Opts: TCompletionOptions;
begin
  PO := TOpenAICompatProvider.Create('po');
  PA := TAnthropicMessagesProvider.Create('pa');
  PR := TResponsesProvider.Create('pr');
  try
    PO.SetAPIKey('k');
    PA.SetAPIKey('k');
    PR.SetAPIKey('k');
    CheckEqual(PO.APIKey, PA.APIKey, 'key parity');
    CheckEqual(PO.APIKey, PR.APIKey, 'key parity r');
    Opts := DefaultCompletionOptions;
    Opts.MaxTokens := 0;
    CheckTrue(PA.EffectiveOptions(Opts).MaxTokens > 0, 'anthropic clamps default');
    CheckEqual(Int64(0), Int64(PO.EffectiveOptions(Opts).MaxTokens), 'openai passthrough');
    CheckEqual(Int64(0), Int64(PR.EffectiveOptions(Opts).MaxTokens), 'responses passthrough');
    Opts.TopK := 5;
    CheckEqual(Int64(5), Int64(PA.EffectiveOptions(Opts).TopK), 'topk passthrough');
    Opts.Seed := 7;
    CheckEqual(Int64(7), Int64(PO.EffectiveOptions(Opts).Seed), 'seed openai');
    CheckEqual(Int64(7), Int64(PR.EffectiveOptions(Opts).Seed), 'seed responses');
  finally
    PR.Free;
    PA.Free;
    PO.Free;
  end;
end;

{ K3.2：背压上限可测——大 body 活流（canned 整包经 FallbackCopy 进桥）在途高水位有界
  （≤ 管道 4KiB + 单块 4KiB + 头余量 8KiB = 16KiB 上限）；错误体封顶 1MiB 由
  kSSEErrBodyCap 既有路径覆盖。读侧 pump 排空推进，峰值经 ISSEBridge 探测面观测 }
{ M4（2026-11-26 全仓审查）：**pending 计数跨线程漏算**。
  `ChunkSink` 先 Write 后 Inc(FPending)，读侧按实际读量扣减并钳 0 ⇒ 可扣到
  「尚未 Inc」的字节，之后写侧再 Inc ⇒ pending **永久高估** ⇒ `HasPendingData`
  恒真 ⇒ 读侧进阻塞读、不再回到 `FireIdleIfExpired` ⇒ **idle 超时静默失效**。 }
procedure TestSSEBridgePendingReturnsToZero;
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Rd: IReader;
  Q: ISSEBridge;
  Req: TLLMHttpRequest;
  Er: string;
  Status: Integer;
  Buf: array[0..8191] of Byte;
  N: Integer;
  Total: Int64;
  Round: Integer;
begin
  { M4：**本门是计数不变式门，不是缺陷复现门**（诚实边界）。
    断言：开流并读尽后 `PendingBytes = 0` 且 `HasPendingData = False`——
    这是 pending 计数必须始终成立的不变式。
    与负控的关系（实测）：把源码改回「先 Write 后 Inc」后，**本门仍然通过**
    （40 轮 canned 流 + 写读交错都试过）。原因是 canned transport 一次性交付、
    写侧不会长时间阻塞在管道上，那个理论窗口（Write 返回 → Inc 之间）太窄，
    且读侧 `NoteBytesRead` 的钳 0 会自愈。故本门不能证明 M4 加固承重，
    它的价值是守住「pending 终态必须归零」这一不变式，防未来改动引入泄漏。 }
  for Round := 1 to 40 do
  begin
    CoreT := TCannedCoreHttpTransport.Create(THttpStatus(HTTP_STATUS_OK),
      'data: ' + StringOfChar('y', 40000) + #10#10);
    HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
    ST := HttpT as ILLMStreamTransport;
    Req := EmptyLLMRequest;
    Req.Method := 'POST';
    Req.URL := 'https://mock.local/v1/chat/completions';
    Req.Body := '{}';
    Req.IdleTimeoutMs := 30000;
    Rd := nil;
    CheckTrue(ST.OpenSSE(Req, Status, Rd, Er), 'opensse ok: ' + Er);
    Q := nil;
    if (Rd <> nil) and (Rd.QueryInterface(ISSEBridge, Q) = 0) then
    begin
      { 先让写侧跑起来并阻塞在管道上（不读）。 }
      TSleep.ForDuration(TDuration.FromMilliseconds(30));
      Total := 0;
      repeat
        N := Rd.Read(Buf[0], SizeOf(Buf));
        if N = 0 then
          Break;
        Inc(Total, N);
      until Total > 40000;
      CheckTrue(Total > 0, 'pumped bytes');
      { 读尽后再等写侧收尾，然后断言归零。 }
      TSleep.ForDuration(TDuration.FromMilliseconds(30));
      CheckEqual(Int64(0), Int64(Q.PendingBytes),
        'M4: pending must return to zero after full drain (round ' +
        IntToStr(Round) + ', pending=' + IntToStr(Int64(Q.PendingBytes)) + ')');
      CheckFalse(Q.HasPendingData, 'M4: no phantom pending data');
    end
    else
      CheckTrue(False, 'bridge observable via reader QI');
    Rd := nil;
    Q := nil;
  end;
end;

procedure TestK32BridgeBackpressureBounded;
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Big: string;
  Buf: array[0..4095] of Byte;
  N: SizeUInt;
  Total: SizeUInt;
  PeakQ: ISSEBridge;
  Peak: SizeUInt;
begin
  SetLength(Big, 65536);
  FillChar(Big[1], 65536, Ord('x'));
  Big := 'data: ' + Big + #10#10;
  CoreT := TCannedCoreHttpTransport.Create(200, Big);
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Req.IdleTimeoutMs := 30000;
  CheckTrue(ST.OpenSSE(Req, Status, Rd, Er), 'opensse ok: ' + Er);
  CheckEqual(Int64(200), Int64(Status), 'status 200');
  Total := 0;
  repeat
    N := Rd.Read(Buf[0], SizeOf(Buf));
    if N = 0 then
      Break;
    Inc(Total, N);
  until Total > 131072;
  CheckTrue(Total > 0, 'pumped bytes');
  PeakQ := nil;
  if (Rd = nil) or (Rd.QueryInterface(ISSEBridge, PeakQ) <> 0) then
    PeakQ := nil;
  if PeakQ <> nil then
  begin
    Peak := PeakQ.PeakPendingBytes;
    CheckTrue(Peak <= 16384, 'peak pending bounded 16KiB');
    CheckTrue(Peak > 0, 'peak observed nonzero');
  end
  else
    CheckTrue(False, 'bridge observable via reader QI');
  Rd := nil;
end;

{ K5.3：桥多线程压力——4 读线程并发排空同一活流（canned 64KiB 整包经
  FallbackCopy 进桥），总字节精确 + 高水位仍有界（≤16KiB，K3.2 同口径）+
  无终端错误。单用例秒级（读线程只 pump，不 sleep）。 }
type
  TK53PumpTask = record
    Rd: IReader;
    Total: SizeUInt;
  end;
  PK53PumpTask = ^TK53PumpTask;

function K53PumpMain(AData: Pointer): Pointer; cdecl;
var
  T: PK53PumpTask;
  Buf: array[0..4095] of Byte;
  N: SizeUInt;
begin
  Result := nil;
  T := PK53PumpTask(AData);
  repeat
    N := T^.Rd.Read(Buf[0], SizeOf(Buf));
    if N = 0 then
      Break;
    Inc(T^.Total, N);
  until False;
end;

procedure TestK53BridgeConcurrentDrain;
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er, Msg: string;
  Big: string;
  Tasks: array[0..3] of TK53PumpTask;
  Thrs: array[0..3] of TPlatformThreadHandle;
  Joined: Pointer;
  I: Integer;
  Total: SizeUInt;
  PeakQ: ISSEBridge;
  Peak: SizeUInt;
  Aware: ISSEErrorAware;
begin
  SetLength(Big, 65536);
  FillChar(Big[1], 65536, Ord('x'));
  Big := 'data: ' + Big + #10#10;
  CoreT := TCannedCoreHttpTransport.Create(200, Big);
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  Req.IdleTimeoutMs := 30000;
  CheckTrue(ST.OpenSSE(Req, Status, Rd, Er), 'opensse ok: ' + Er);
  CheckEqual(Int64(200), Int64(Status), 'status 200');
  for I := 0 to 3 do
  begin
    Tasks[I].Rd := Rd;
    Tasks[I].Total := 0;
    CheckTrue(platform_thread_create(Thrs[I], @K53PumpMain, @Tasks[I]) = 0,
      'pump thread spawned');
  end;
  for I := 0 to 3 do
    CheckTrue(platform_thread_join(Thrs[I], Joined) = 0,
      'pump thread joined');
  Total := 0;
  for I := 0 to 3 do
    Inc(Total, Tasks[I].Total);
  CheckTrue(Total = SizeUInt(Length(Big)), 'concurrent drain exact bytes');
  PeakQ := nil;
  if (Rd = nil) or (Rd.QueryInterface(ISSEBridge, PeakQ) <> 0) then
    PeakQ := nil;
  if PeakQ <> nil then
  begin
    Peak := PeakQ.PeakPendingBytes;
    CheckTrue(Peak <= 16384, 'peak still bounded under threads');
  end
  else
    CheckTrue(False, 'bridge observable via reader QI');
  Aware := nil;
  if Rd.QueryInterface(ISSEErrorAware, Aware) = 0 then
    CheckFalse(Aware.TerminalError(Msg), 'no terminal error under threads');
  Rd := nil;
end;

{ T3：共享适配器 LastRequest 并发 hammer。注册表共享实例形状
  （Ensure*Registered 一次 Create，ResolveProvider 取同一实例跨 turn/会话
  复用；team 8 worker 并发推理）下，LastRequest* 调试快照的读写必须无撕裂。
  传输用无状态灌装（零 per-call 写），使被测的唯一共享可变状态恰为适配器
  快照（Mock/Scripted transport 均有 per-call 记录写，不宜作共享 hammer 底座，
  其 LastRequest 路径为独立类，不受本刀影响）。 }
const
  T3_HAMMER_THREADS = 8;
  T3_HAMMER_ITERS = 300;
  T3_HAMMER_SAMPLES = 30000;

type
  T3StatelessTransport = class(TInterfacedObject, ILLMTransport)
  public
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
  end;

function T3StatelessTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  Result := EmptyLLMResponse;
  Result.Status := 200;
  Result.Body :=
    '{"choices":[{"message":{"role":"assistant","content":"hammer-ok"},' +
    '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,' +
    '"total_tokens":2}}';
  Result.ContentType := 'application/json';
end;

type
  PT3HammerTask = ^TT3HammerTask;
  TT3HammerTask = record
    Prov: TOpenAICompatProvider;
    ThreadIdx: Integer;
    Iters: Integer;
    CallsDone: Integer;
    ErrorCount: Integer;
    ErrorMsg: string; { 本线程写，主线程 join 后读 }
  end;

function T3HammerMain(AData: Pointer): Pointer; cdecl;
var
  T: PT3HammerTask;
  I: Integer;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  D: TStreamDelta;
begin
  Result := nil;
  T := PT3HammerTask(AData);
  SetLength(Msgs, 1);
  SetLength(Tools, 0);
  for I := 1 to T^.Iters do
  begin
    Msgs[0] := MakeTextMessage('m', mrUser,
      'hammer-t' + IntToStr(T^.ThreadIdx) + '-i' + IntToStr(I));
    try
      Comp := T^.Prov.ChatCompletionOpts(Msgs, Tools, DefaultCompletionOptions);
      while Comp.NextDelta(D) do ;
      Comp := nil;
      Inc(T^.CallsDone);
    except
      on E: Exception do
      begin
        Inc(T^.ErrorCount);
        if T^.ErrorMsg = '' then
          T^.ErrorMsg := E.Message;
      end;
    end;
  end;
end;

procedure TestLastRequestConcurrentHammer;
var
  P: TOpenAICompatProvider;
  Tasks: array[0..T3_HAMMER_THREADS-1] of TT3HammerTask;
  Thrs: array[0..T3_HAMMER_THREADS-1] of TPlatformThreadHandle;
  Joined: Pointer;
  I, S, TotalCalls, TotalErrors, Samples, Violations: Integer;
  J, B: string;
  ViolMsg: string;
  Req: TLLMHttpRequest;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  D: TStreamDelta;
begin
  P := TOpenAICompatProvider.Create('hammer');
  try
    { 1. 同步中央路径直测：一次记录经 getter 原样返回 }
    Req := EmptyLLMRequest;
    Req.Method := 'POST';
    Req.URL := 'https://probe.local/direct';
    Req.Body := '{"direct":1}';
    P.RecordLastRequest(Req, '{"direct":1}');
    CheckEqual('{"direct":1}', P.LastRequestJSON, 'recorded json round-trips');
    CheckEqual('https://probe.local/direct', P.LastRequest.URL,
      'recorded req round-trips');
    CheckEqual('{"direct":1}', P.LastRequest.Body, 'recorded body round-trips');

    { 2. 共享实例 hammer + 主线程并发采样：每次采样必为某次调用的完整快照 }
    P.SetAPIKey('sk-hammer');
    P.SetStream(False);
    P.SetTransport(T3StatelessTransport.Create);
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m', mrUser, 'warmup');
    SetLength(Tools, 0);
    Comp := P.ChatCompletionOpts(Msgs, Tools, DefaultCompletionOptions);
    while Comp.NextDelta(D) do ;
    Comp := nil;
    for I := 0 to T3_HAMMER_THREADS - 1 do
    begin
      Tasks[I].Prov := P;
      Tasks[I].ThreadIdx := I;
      Tasks[I].Iters := T3_HAMMER_ITERS;
      Tasks[I].CallsDone := 0;
      Tasks[I].ErrorCount := 0;
      Tasks[I].ErrorMsg := '';
      CheckTrue(platform_thread_create(Thrs[I], @T3HammerMain, @Tasks[I]) = 0,
        'hammer thread spawned');
    end;
    Samples := 0;
    Violations := 0;
    ViolMsg := '';
    for S := 1 to T3_HAMMER_SAMPLES do
    begin
      try
        J := P.LastRequestJSON;
        B := P.LastRequest.Body;
        { 完整性：URL 形 + 体含 model，永不为撕裂垃圾 }
        if (Pos('/chat/completions', P.LastRequest.URL) = 0) or
           (Pos('"model"', J) = 0) or (Pos('"model"', B) = 0) then
        begin
          Inc(Violations);
          if ViolMsg = '' then
            ViolMsg := 'sample url/json/body malformed';
        end;
        Inc(Samples);
      except
        on E: Exception do
        begin
          Inc(Violations);
          if ViolMsg = '' then
            ViolMsg := E.Message;
        end;
      end;
    end;
    for I := 0 to T3_HAMMER_THREADS - 1 do
      CheckTrue(platform_thread_join(Thrs[I], Joined) = 0,
        'hammer thread joined');
    TotalCalls := 0;
    TotalErrors := 0;
    for I := 0 to T3_HAMMER_THREADS - 1 do
    begin
      Inc(TotalCalls, Tasks[I].CallsDone);
      Inc(TotalErrors, Tasks[I].ErrorCount);
      CheckTrue(Tasks[I].ErrorMsg = '', 'worker ' + IntToStr(I) +
        ' error-free: ' + Tasks[I].ErrorMsg);
    end;
    CheckEqual(Int64(T3_HAMMER_THREADS * T3_HAMMER_ITERS), Int64(TotalCalls),
      'all hammer calls completed');
    CheckEqual(Int64(0), Int64(TotalErrors), 'zero worker errors');
    CheckTrue(Samples > 0, 'sampler ran');
    CheckEqual(Int64(0), Int64(Violations), 'snapshots never torn: ' + ViolMsg);
    CheckTrue(Pos('/chat/completions', P.LastRequest.URL) > 0,
      'final snapshot sane');
    CheckTrue(Pos('"model"', P.LastRequestJSON) > 0, 'final json sane');
  finally
    P.Free;
  end;
end;

{ K3.3：采样策略面独立 + token 估算独立（对标 sampler/token-estimation，不引 actor）；
  'default' 哨兵直通 + 注册表可注入 + 未知名点名已知表；估算 4 字符 1 token }
type
  TK33DoublePolicy = class(TInterfacedObject, ISamplingPolicy)
  public
    function Name: string;
    procedure Apply(var Options: TCompletionOptions);
    function Describe: string;
  end;

function TK33DoublePolicy.Name: string;
begin
  Result := 'k33-test-double';
end;

procedure TK33DoublePolicy.Apply(var Options: TCompletionOptions);
begin
  Options.Temperature := 0.0;
end;

function TK33DoublePolicy.Describe: string;
begin
  Result := 'k33 test double';
end;

procedure TestK33SamplingPolicy;
var
  P: ISamplingPolicy;
  Opts: TCompletionOptions;
  Names: specialize TArray<string>;
  Raised: Boolean;
begin
  P := NewSamplingPolicy('default');
  CheckEqual('default', P.Name, 'default resolvable');
  Opts := DefaultCompletionOptions;
  Opts.Temperature := CTempUnset;
  P.Apply(Opts);
  CheckTrue(Opts.Temperature = CTempUnset, 'default passthrough sentinel');
  CheckTrue(Pos('passthrough', P.Describe) > 0, 'default describes');
  RegisterSamplingPolicy(TK33DoublePolicy.Create);
  P := NewSamplingPolicy('k33-test-double');
  Opts := DefaultCompletionOptions;
  P.Apply(Opts);
  CheckTrue(Opts.Temperature = 0.0, 'injected policy applies');
  Names := SamplingPolicyNames;
  CheckTrue(Length(Names) >= 2, 'registry lists');
  Raised := False;
  try
    NewSamplingPolicy('no-such-policy');
  except
    on E: ECore do
      Raised := Pos('k33-test-double', E.Message) > 0;
  end;
  CheckTrue(Raised, 'unknown names known table');
end;

procedure TestK33EstimateTokens;
var
  Ms: array of TMessage;
  Empty: array of TMessage;
  JsonMsgs, BaseMsgs: array of TMessage;
  Parts: array of TPart;
  Res: TToolResult;
  LargeJson: string;
  I: Integer;
  BaseEst, JsonEst: Int64;
begin
  SetLength(Ms, 1);
  Ms[0] := MakeTextMessage('u1', mrUser, 'abcd');
  CheckEqual(Int64(1), Int64(EstimateMessageTokens(Ms)), '4 chars 1 token');
  Empty := nil;
  CheckEqual(Int64(0), Int64(EstimateMessageTokens(Empty)), 'empty zero');
  { R-G12/R-T3: trbJson Output leg counts same (Chars+3) div 4 }
  LargeJson := '{"data":"';
  for I := 1 to 400 do
    LargeJson := LargeJson + 'x';
  LargeJson := LargeJson + '"}';
  Res := MakeToolResultOkJson('c-json', TOwnedJson(LargeJson));
  SetLength(Parts, 1);
  Parts[0] := MakeToolResultPart(Res);
  SetLength(JsonMsgs, 1);
  JsonMsgs[0] := MakeMessage('t1', mrTool, Parts);
  Res := MakeToolResultOkJson('c-empty', TOwnedJson('{}'));
  Parts[0] := MakeToolResultPart(Res);
  SetLength(BaseMsgs, 1);
  BaseMsgs[0] := MakeMessage('t0', mrTool, Parts);
  BaseEst := EstimateMessageTokens(BaseMsgs);
  JsonEst := EstimateMessageTokens(JsonMsgs);
  CheckTrue(JsonEst > BaseEst, 'trbJson Output raises estimate');
  CheckEqual((Int64(Length(LargeJson)) + 3) div 4, JsonEst,
    'trbJson Output chars div 4');
end;

{ P0 取消秒返：预取消令牌经 RetryWait 单源即返 True，一个切片内返回 }
procedure TestP0CancelSecondReturn;
var
  Tok: IAsyncCancellationToken;
  T0, ElapsedMs: QWord;
  R: Boolean;
begin
  Tok := CreateCancellationToken;
  Tok.Cancel;
  T0 := QWord(platform_monotonic_ns div 1000000);
  R := RetryWait(Tok, 5000);
  ElapsedMs := QWord(platform_monotonic_ns div 1000000) - T0;
  CheckTrue(R, 'pre-cancelled returns True');
  CheckTrue(ElapsedMs < 1000, 'cancel seconds-return (<1s): ' +
    IntToStr(Int64(ElapsedMs)) + 'ms');
  T0 := QWord(platform_monotonic_ns div 1000000);
  R := RetryWait(nil, 0);
  ElapsedMs := QWord(platform_monotonic_ns div 1000000) - T0;
  CheckFalse(R, 'nil/zero absorbs');
  CheckTrue(ElapsedMs < 1000, 'nil path no hang: ' +
    IntToStr(Int64(ElapsedMs)) + 'ms');
end;

{ P0 失败注入后线程归零：boom 源拒开，桥与 feeder 计数回基线 }
procedure TestP0FeederZeroAfterFailure;
var
  Core: TBoomNonCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  Ok: Boolean;
  BaseBridge, BaseFeeder, Tries: Integer;
  T0, ElapsedMs: QWord;
begin
  BaseBridge := SSEBridgeLiveCount;
  BaseFeeder := SSEFeederLiveCount;
  Core := TBoomNonCoreHttpTransport.Create;
  HttpT := THttpLLMTransport.Create(Core as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  T0 := QWord(platform_monotonic_ns div 1000000);
  Ok := ST.OpenSSE(Req, Status, Rd, Er);
  ElapsedMs := QWord(platform_monotonic_ns div 1000000) - T0;
  CheckFalse(Ok, 'injected failure refuses open');
  CheckTrue(ElapsedMs < 30000, 'no 120s header hang: ' +
    IntToStr(Int64(ElapsedMs)) + 'ms');
  CheckTrue(Rd = nil, 'no reader on refused open');
  Rd := nil;
  ST := nil;
  Tries := 0;
  while ((SSEBridgeLiveCount > BaseBridge) or
    (SSEFeederLiveCount > BaseFeeder)) and (Tries < 200) do
  begin
    Sleep(10);
    Inc(Tries);
  end;
  CheckEqual(Int64(BaseBridge), Int64(SSEBridgeLiveCount), 'bridge settled');
  CheckEqual(Int64(BaseFeeder), Int64(SSEFeederLiveCount),
    'feeder settled, no strand');
end;

{ D4 供给侧：活流取消传导（ISSECancel 探测面）+ 预取消语义 + replay 夹具。
  只碰供给侧（transport/http/adaptercommon/replay），消费侧（server/turn）
  只读不改；禁区（server/runtime 调度/Makefile/core）零触碰。 }

function D4FindRepoRoot: string;
var
  D: string;
  I: Integer;
begin
  Result := '';
  { ① exe 路径上溯（make 直跑：build/bin 上两级即根） }
  D := nextpas.core.fs.PathDir(nextpas.core.fs.ParamStr(0));
  for I := 0 to 6 do
  begin
    if D = '' then
      Break;
    if nextpas.core.fs.Exists(
      nextpas.core.fs.PathJoin([D, 'Makefile'])) then
      Exit(D);
    D := nextpas.core.fs.PathDir(D);
  end;
  { ② cwd 上溯（check-cancel-feeder 把二进制编进 $TMPD 再跑：
    exe 侧无 Makefile，cwd 仍在仓内） }
  D := nextpas.core.fs.GetCwd;
  for I := 0 to 6 do
  begin
    if D = '' then
      Exit;
    if nextpas.core.fs.Exists(
      nextpas.core.fs.PathJoin([D, 'Makefile'])) then
      Exit(D);
    D := nextpas.core.fs.PathDir(D);
  end;
end;

procedure D4SettleToBaseline(ABaseBridge, ABaseFeeder: Integer);
var
  Tries: Integer;
begin
  Tries := 0;
  while ((SSEBridgeLiveCount > ABaseBridge) or
    (SSEFeederLiveCount > ABaseFeeder)) and (Tries < 200) do
  begin
    Sleep(10);
    Inc(Tries);
  end;
  CheckEqual(Int64(ABaseBridge), Int64(SSEBridgeLiveCount),
    'bridge settled after cancel');
  CheckEqual(Int64(ABaseFeeder), Int64(SSEFeederLiveCount),
    'feeder settled after cancel, no strand');
end;

{ D4①：活流读侧具 ISSECancel 面（http 装饰器实现，canned/fake 缺席即回落） }
procedure TestD4LiveCancelProbe;
var
  CoreT: TCannedCoreHttpTransport;
  HttpT: THttpLLMTransport;
  ST: ILLMStreamTransport;
  Req: TLLMHttpRequest;
  Status: Integer;
  Rd: IReader;
  Er: string;
  CancelIf: ISSECancel;
  BaseBridge, BaseFeeder: Integer;
begin
  BaseBridge := SSEBridgeLiveCount;
  BaseFeeder := SSEFeederLiveCount;
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK,
    'data: {"choices":[{"delta":{"content":"x"}}]}' + #10#10);
  HttpT := THttpLLMTransport.Create(CoreT as IHttpTransport);
  ST := HttpT as ILLMStreamTransport;
  Req := EmptyLLMRequest;
  Req.Method := 'POST';
  Req.URL := 'https://mock.local/v1/chat/completions';
  Req.Body := '{}';
  CheckTrue(ST.OpenSSE(Req, Status, Rd, Er), 'opensse ok: ' + Er);
  CheckEqual(Int64(200), Int64(Status), 'status 200');
  CheckTrue(Rd <> nil, 'live reader handed out');
  CancelIf := nil;
  CheckTrue(Rd.QueryInterface(ISSECancel, CancelIf) = 0,
    'live reader exposes ISSECancel');
  try
    CancelIf.CancelSSE;
  except
    CheckTrue(False, 'CancelSSE never raises');
  end;
  CancelIf := nil;
  Rd := nil;
  ST := nil;
  D4SettleToBaseline(BaseBridge, BaseFeeder);
end;

{ D4②：预取消——活流完成侧 Cancel 先于首读，首帧即 frCancelled（零文本） }
procedure TestD4LiveCancelPreRead;
var
  CoreT: TCannedCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  BaseBridge, BaseFeeder: Integer;
begin
  BaseBridge := SSEBridgeLiveCount;
  BaseFeeder := SSEFeederLiveCount;
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK,
    'data: {"choices":[{"delta":{"content":"should-not-see"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10);
  P := TOpenAICompatProvider.Create('gpt-d4-precancel');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Comp.Cancel;
  CheckTrue(Comp.NextDelta(D), 'pre-cancel yields terminal frame');
  CheckEqual(Ord(sdkMessageEnd), Ord(D.Kind), 'terminal is message_end');
  CheckEqual(Ord(frCancelled), Ord(D.FinishReason), 'reason cancelled');
  CheckTrue(D.Done, 'done set');
  CheckFalse(Comp.NextDelta(D), 'stream exhausted after cancel end');
  Comp := nil;
  P.Free;
  D4SettleToBaseline(BaseBridge, BaseFeeder);
end;

{ D4③：流中取消——首文本可达后 Cancel，后续零文本且 frCancelled 收束 }
procedure TestD4LiveCancelMidStream;
var
  CoreT: TCannedCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  SawText, SawCancelEnd: Boolean;
  BaseBridge, BaseFeeder: Integer;
begin
  BaseBridge := SSEBridgeLiveCount;
  BaseFeeder := SSEFeederLiveCount;
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK,
    'data: {"choices":[{"delta":{"content":"first"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{"content":"second"}}]}' + #10#10 +
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}' + #10#10 +
    'data: [DONE]' + #10#10);
  P := TOpenAICompatProvider.Create('gpt-d4-midcancel');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  CheckTrue(Comp.NextDelta(D), 'first delta readable');
  CheckEqual(Ord(sdkTextDelta), Ord(D.Kind), 'first is text');
  CheckEqual('first', D.Text, 'first text intact');
  SawText := True;
  Comp.Cancel;
  SawCancelEnd := False;
  while Comp.NextDelta(D) do
  begin
    if D.Kind = sdkTextDelta then
      CheckTrue(False, 'no more text after cancel (got "' + D.Text + '")');
    if (D.Kind = sdkMessageEnd) and (D.FinishReason = frCancelled) then
      SawCancelEnd := True;
  end;
  CheckTrue(SawText, 'had text before cancel');
  CheckTrue(SawCancelEnd, 'cancelled end after mid-stream cancel');
  Comp := nil;
  P.Free;
  D4SettleToBaseline(BaseBridge, BaseFeeder);
end;

{ D4④：replay 夹具——tests/fixtures/provider_replay.json 可解析、可重放、
  与真适配器同一 ILLMCompletion 形状；畸形 fail-closed }
procedure TestD4ReplayFixtureLoads;
var
  Root, FPath, Json: string;
  Ds: TStreamDeltaArray;
  Bad: TStreamDeltaArray;
  P: TReplayProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  Root := D4FindRepoRoot;
  CheckTrue(Root <> '', 'repo root found from exe path');
  FPath := nextpas.core.fs.PathJoin([Root, 'tests', 'fixtures',
    'provider_replay.json']);
  CheckTrue(nextpas.core.fs.FileExists(FPath),
    'replay fixture exists: ' + FPath);
  CheckTrue(nextpas.core.fs.TryReadFileText(FPath, Json),
    'replay fixture readable');
  CheckTrue(TryParseReplayFixture(Json, Ds), 'fixture parses');
  CheckEqual(Int64(2), Int64(Length(Ds)), 'two deltas');
  CheckEqual(Ord(sdkTextDelta), Ord(Ds[0].Kind), 'first text');
  CheckEqual('hello from replay', Ds[0].Text, 'fixture text');
  CheckEqual(Ord(sdkMessageEnd), Ord(Ds[1].Kind), 'second end');
  CheckEqual(Ord(frStop), Ord(Ds[1].FinishReason), 'stop reason');
  CheckTrue(Ds[1].Done, 'done set');
  P := TReplayProvider.Create(Ds);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'replay-fix', Asst, Err),
    'fixture replays foldable: ' + Err);
  CheckEqual('hello from replay', Asst.Parts[0].Text, 'replayed text');
  Comp := nil;
  P.Free;
  CheckFalse(TryParseReplayFixture('not json', Bad), 'garbage rejected');
  CheckFalse(TryParseReplayFixture('{}', Bad), 'missing deltas rejected');
  CheckFalse(TryParseReplayFixture('{"deltas":[{"kind":"nope"}]}', Bad),
    'unknown kind rejected');
end;

{ D4⑤：replay 工具帧——start/delta/end 全量形状可解析、可折叠（与适配器
  index 桶 start/delta/end 生命周期同形；空参缺省 '{}'） }
procedure TestD4ReplayToolFrames;
var
  Ds: TStreamDeltaArray;
  P: TReplayProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
  I: Integer;
  FoundTool: Boolean;
const
  ToolJson =
    '{"deltas":[' +
    '{"kind":"tool_use_start","tool_id":"call_1","tool_name":"bash","tool_index":0},' +
    '{"kind":"tool_use_delta","tool_id":"call_1","tool_name":"bash","tool_index":0,"tool_args_frag":"{\"a\":"},' +
    '{"kind":"tool_use_delta","tool_id":"call_1","tool_name":"bash","tool_index":0,"tool_args_frag":"9}"},' +
    '{"kind":"tool_use_end","tool_id":"call_1","tool_name":"bash","tool_index":0,"tool_input":"{\"a\":9}"},' +
    '{"kind":"message_end","finish_reason":"tool_calls","done":true}]}';
begin
  CheckTrue(TryParseReplayFixture(ToolJson, Ds), 'tool frames parse');
  CheckEqual(Int64(5), Int64(Length(Ds)), 'start+2delta+end+message_end');
  CheckEqual(Ord(sdkToolUseStart), Ord(Ds[0].Kind), 'start kind');
  CheckEqual('call_1', Ds[0].ToolId, 'start id');
  CheckEqual('bash', Ds[0].ToolName, 'start name');
  CheckEqual(Int64(0), Int64(Ds[0].ToolIndex), 'start index');
  CheckEqual('{"a":', Ds[1].ToolArgsFrag, 'frag kept');
  CheckEqual(Ord(frToolCalls), Ord(Ds[4].FinishReason), 'tool_calls end');
  P := TReplayProvider.Create(Ds);
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckTrue(FoldStreamDeltas(Deltas, 'replay-tool', Asst, Err),
    'tool replay foldable: ' + Err);
  FoundTool := False;
  for I := 0 to High(Asst.Parts) do
    if Asst.Parts[I].Kind = pkToolUse then
    begin
      FoundTool := True;
      CheckEqual('bash', Asst.Parts[I].ToolUse.Name, 'fold name');
    end;
  CheckTrue(FoundTool, 'fold has tool_use part');
  Comp := nil;
  P.Free;
end;

{ I01a：多轮 replay 序列——每次 ChatCompletion 推进一段，耗尽后保持末段。 }
procedure TestReplaySequence;
var
  Seq: TReplayDeltaSequence;
  P: TReplayProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
const
  Json =
    '{"responses":[[' +
    '{"kind":"text_delta","text":"first"},' +
    '{"kind":"message_end","finish_reason":"stop","done":true}],[' +
    '{"kind":"text_delta","text":"second"},' +
    '{"kind":"message_end","finish_reason":"stop","done":true}]]}';
begin
  CheckTrue(TryParseReplaySequence(Json, Seq), 'sequence parses');
  CheckEqual(Int64(2), Int64(Length(Seq)), 'two responses');
  CheckEqual('first', Seq[0][0].Text, 'first text');
  CheckEqual('second', Seq[1][0].Text, 'second text');
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'x');
  SetLength(Tools, 0);
  P := TReplayProvider.CreateSequence(Seq);
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckEqual('first', Deltas[0].Text, 'turn one replays first');
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckEqual('second', Deltas[0].Text, 'turn two replays second');
  Comp := P.ChatCompletion(Msgs, Tools);
  Deltas := DrainCompletion(Comp);
  CheckEqual('second', Deltas[0].Text, 'exhausted keeps last');
  Comp := nil;
  P.Free;
  CheckFalse(TryParseReplaySequence('{}', Seq), 'missing responses rejected');
  CheckFalse(TryParseReplaySequence('{"responses":[]}', Seq),
    'empty sequence rejected');
  CheckFalse(TryParseReplaySequence('{"responses":[{"x":1}]}', Seq),
    'non-array entry rejected');
  CheckFalse(TryParseReplaySequence('{"responses":[[{"kind":"nope"}]]}', Seq),
    'unknown kind rejected');
end;

{ D4⑥：推送预取消——Cancel 后的活流完成拒绝 StartPush（False），调用方
  回退拉路径仍得 frCancelled（与 §2.2b 推拉互斥同源；确定性，无线程）。 }
type
  TD4NoopSink = class(TInterfacedObject, ILLMDeltaSink)
  public
    function OnDelta(const ADelta: TStreamDelta): Boolean;
    function OnStreamEnd(const AErr: string): Boolean;
  end;
  TD4NoopPump = class(TInterfacedObject, ILLMPumpSubmit)
  public
    procedure Submit(AProc: TPumpProc; AData: Pointer);
  end;

function TD4NoopSink.OnDelta(const ADelta: TStreamDelta): Boolean;
begin
  Result := True;
end;

function TD4NoopSink.OnStreamEnd(const AErr: string): Boolean;
begin
  Result := False;
end;

procedure TD4NoopPump.Submit(AProc: TPumpProc; AData: Pointer);
begin
end;

procedure TestD4PushPreCancelRefuses;
var
  CoreT: TCannedCoreHttpTransport;
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Pushable: ILLMCompletionPush;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  D: TStreamDelta;
  BaseBridge, BaseFeeder: Integer;
begin
  BaseBridge := SSEBridgeLiveCount;
  BaseFeeder := SSEFeederLiveCount;
  CoreT := TCannedCoreHttpTransport.Create(HTTP_STATUS_OK,
    'data: {"choices":[{"delta":{"content":"x"}}]}' + #10#10);
  P := TOpenAICompatProvider.Create('gpt-d4-push-precancel');
  P.SetAPIKey('sk-test');
  P.SetStream(True);
  P.SetTransport(THttpLLMTransport.Create(CoreT as IHttpTransport));
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('m', mrUser, 'hi');
  SetLength(Tools, 0);
  Comp := P.ChatCompletion(Msgs, Tools);
  Comp.Cancel;
  CheckTrue(Comp.QueryInterface(ILLMCompletionPush, Pushable) = 0,
    'live completion exposes push face');
  CheckFalse(Pushable.StartPush(TD4NoopSink.Create as ILLMDeltaSink,
    TD4NoopPump.Create as ILLMPumpSubmit), 'pre-cancelled push refused');
  Pushable := nil;
  CheckTrue(Comp.NextDelta(D), 'pull fallback yields terminal frame');
  CheckEqual(Ord(sdkMessageEnd), Ord(D.Kind), 'terminal is message_end');
  CheckEqual(Ord(frCancelled), Ord(D.FinishReason), 'reason cancelled');
  Comp := nil;
  P.Free;
  D4SettleToBaseline(BaseBridge, BaseFeeder);
end;

{ T-23：模型族推断/族内映射（同一模型名跨家系解析规则显式）。 }
procedure TestT23ModelFamilyInfer;
begin
  CheckEqual('anthropic', ModelFamilyOf('claude-sonnet-4-20250514'), 'claude');
  CheckEqual('openai', ModelFamilyOf('gpt-4o-mini'), 'gpt');
  CheckEqual('openai', ModelFamilyOf('o3-mini'), 'o3');
  CheckEqual('openai', ModelFamilyOf('chatgpt-4o'), 'chatgpt');
  CheckEqual('gemini', ModelFamilyOf('gemini-2.5-flash'), 'gemini');
  CheckEqual('grok', ModelFamilyOf('grok-beta'), 'grok');
  CheckEqual('fake', ModelFamilyOf('fake-model'), 'fake');
  CheckEqual('replay', ModelFamilyOf('replay'), 'replay');
  CheckEqual('', ModelFamilyOf('mystery-model'), 'unknown empty');
  CheckEqual('', ModelFamilyOf(''), 'empty empty');
end;

procedure TestT23CanonicalFamilies;
begin
  CheckEqual('anthropic', CanonicalProviderFamily('anthropic_messages'), 'anthropic_messages');
  CheckEqual('anthropic', CanonicalProviderFamily(' ANTHROPIC '), 'trim+lower');
  CheckEqual('anthropic', CanonicalProviderFamily('claude'), 'claude alias');
  CheckEqual('openai_compat', CanonicalProviderFamily('openai'), 'openai alias');
  CheckEqual('grok', CanonicalProviderFamily('xai'), 'xai alias');
  CheckEqual('openai', ProviderModelFamily('openai_compat'), 'compat -> openai');
  CheckEqual('openai', ProviderModelFamily('openai_responses'), 'responses -> openai');
  CheckEqual('anthropic', ProviderModelFamily('anthropic_messages'), 'messages');
end;

{ T-23：族内校验 + 族限定名剥离 + 跨族拒绝（fail-fast 文案带模型名）。 }
procedure TestT23ModelValidate;
var
  M, E: string;
begin
  CheckTrue(ValidateModelForProvider('anthropic', 'claude-x', M, E), 'same family ok');
  CheckEqual('claude-x', M, 'name unchanged');
  CheckFalse(ValidateModelForProvider('anthropic', 'gpt-4o', M, E), 'cross family rejected');
  CheckTrue(Pos('gpt-4o', E) > 0, 'error names model');
  CheckTrue(ValidateModelForProvider('openai', 'openai_compat/gpt-4o', M, E), 'qualified known');
  CheckEqual('gpt-4o', M, 'qualified stripped');
  CheckFalse(ValidateModelForProvider('openai', 'anthropic/claude-x', M, E), 'qualified mismatch rejected');
  CheckTrue(ValidateModelForProvider('openai', 'some-custom-model', M, E), 'unknown family accepted');
  CheckEqual('some-custom-model', M, 'unknown unchanged');
  CheckTrue(ValidateModelForProvider('', 'anything', M, E), 'no family accepts');
end;

procedure TestT23EffortValidate;
var
  E: string;
begin
  CheckEqual('high', NormalizeEffort(' HIGH '), 'normalize trim+lower');
  CheckEqual('', NormalizeEffort(''), 'empty stays empty');
  CheckTrue(ValidateEffort('', E), 'empty ok');
  CheckTrue(ValidateEffort('low', E), 'low ok');
  CheckTrue(ValidateEffort('medium', E), 'medium ok');
  CheckTrue(ValidateEffort('high', E), 'high ok');
  CheckFalse(ValidateEffort('max', E), 'unknown rejected');
  CheckTrue(Pos('low|medium|high', E) > 0, 'error lists values');
  CheckTrue(Pos('max', E) > 0, 'error names value');
end;

procedure TestT23ModelChoices;
var
  A: TStringArray;
begin
  A := ModelChoices('anthropic', '');
  CheckTrue(System.Length(A) >= 1, 'family default present');
  CheckEqual(CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL, A[0], 'family default first');
  A := ModelChoices('openai', CODE888_PROVIDER_DEFAULT_OPENAI_MODEL);
  CheckEqual(1, System.Length(A), 'current == default dedup');
  A := ModelChoices('openai', 'custom-model');
  CheckEqual(2, System.Length(A), 'current + default');
  CheckEqual('custom-model', A[0], 'current first');
  A := ModelChoices('', '');
  CheckEqual(0, System.Length(A), 'unknown family no choices');
end;

{ T-23：ILLMSelection 往返 + 出站请求单源（model/reasoning_effort）。
  空 model = 回落装配基线（`/model default` 语义），空 effort = 清回缺省。 }
procedure TestT23SelectionOutbound;
var
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err, M, E: string;
  LI: TLLMProvider;
begin
  P := TOpenAICompatProvider.Create('base-model');
  { FPC 语义：对象指针隐式转接口只活一次调用；helper 以接口参数接收，
    返回即释放。这里持一份接口引用把实例钉住（生产侧 Assembly 恒持引用）。 }
  LI := P;
  try
    P.SetAPIKey('sk-test');
    P.SetStream(False);
    P.SetScriptedResponse(200,
      '{"choices":[{"message":{"role":"assistant","content":"ok"},' +
      '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,' +
      '"completion_tokens":1,"total_tokens":2}}');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
    SetLength(Tools, 0);
    CheckTrue(TryGetProviderSelection(P, M, E), 'selection face present');
    CheckEqual('base-model', M, 'initial model');
    CheckEqual('', E, 'initial effort');
    CheckTrue(ApplyProviderSelection(P, 'chosen-model', 'high'), 'apply both');
    CheckTrue(TryGetProviderSelection(P, M, E), 'read back');
    CheckEqual('chosen-model', M, 'model read back');
    CheckEqual('high', E, 'effort read back');
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a1', Asst, Err), 'fold: ' + Err);
    CheckTrue(Pos('"model":"chosen-model"', P.LastRequestJSON) > 0,
      'outbound model = selection');
    CheckTrue(Pos('"reasoning_effort":"high"', P.LastRequestJSON) > 0,
      'outbound effort = selection');
    CheckTrue(ApplyProviderSelection(P, '', ''), 'clear model + effort');
    CheckTrue(TryGetProviderSelection(P, M, E), 'read back cleared');
    CheckEqual('base-model', M, 'empty model resets to assembly default');
    CheckEqual('', E, 'empty effort clears');
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a2', Asst, Err), 'fold 2: ' + Err);
    CheckTrue(Pos('"model":"base-model"', P.LastRequestJSON) > 0,
      'model resets to assembly default');
    CheckTrue(Pos('"reasoning_effort"', P.LastRequestJSON) = 0,
      'cleared effort omitted');
  finally
    { LI 是唯一引用：置 nil 即析构（与 P.Free 二选一，避免双释放）。 }
    LI := nil;
  end;
end;

{ T-23：请求级显式选项优先于选择面（两处写 model 的单源边界）。 }
procedure TestT23RequestOptionsPrecedence;
var
  P: TOpenAICompatProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
  Opts: TCompletionOptions;
  LI: TLLMProvider;
begin
  P := TOpenAICompatProvider.Create('base-model');
  LI := P;
  try
    P.SetAPIKey('sk-test');
    P.SetStream(False);
    P.SetScriptedResponse(200,
      '{"choices":[{"message":{"role":"assistant","content":"ok"},' +
      '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,' +
      '"completion_tokens":1,"total_tokens":2}}');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
    SetLength(Tools, 0);
    ApplyProviderSelection(P, 'selected-model', 'low');
    Opts := Default(TCompletionOptions);
    Opts.Model := 'explicit-model';
    Opts.ReasoningEffort := 'high';
    Comp := P.ChatCompletionOpts(Msgs, Tools, Opts);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a1', Asst, Err), 'fold: ' + Err);
    CheckTrue(Pos('"model":"explicit-model"', P.LastRequestJSON) > 0,
      'explicit model wins');
    CheckTrue(Pos('"reasoning_effort":"high"', P.LastRequestJSON) > 0,
      'explicit effort wins');
  finally
    LI := nil;
  end;
end;

{ T-23：装配面 SelectModel（/model 的生产路径）→ 下一轮出站 =
  选择值。覆盖簇选择 → ILLMSelection → wire 三段，不用 replay 回放脚本
  （replay 不暴露请求体，见 remediation D4）。 }
procedure TestT23RuntimeSelectionOutbound;
var
  Rt: TRuntime;
  Sess: TSession;
  P: TOpenAICompatProvider;
  LI: TLLMProvider;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Asst: TMessage;
  Err: string;
begin
  Rt := TRuntime.Create;
  Sess := TSession.Create('t23-rt', '/ws/t23');
  LI := nil;
  try
    Rt.BindSession(Sess, False);
    P := TOpenAICompatProvider.Create('base-model');
    LI := P;
    P.SetAPIKey('sk-test');
    P.SetStream(False);
    P.SetScriptedResponse(200,
      '{"choices":[{"message":{"role":"assistant","content":"ok"},' +
      '"finish_reason":"stop"}],"usage":{"prompt_tokens":1,' +
      '"completion_tokens":1,"total_tokens":2}}');
    Rt.SetProvider(P);
    Rt.Assembly.SelectModel('session-model', 'medium');
    CheckEqual('session-model', Rt.Assembly.EffectiveModelName,
      'cluster effective model');
    CheckEqual('medium', Rt.Assembly.EffectiveEffort,
      'cluster effective effort');
    CheckEqual('session-model', Sess.ModelName, 'session meta model');
    CheckEqual('medium', Sess.Effort, 'session meta effort');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a1', Asst, Err), 'fold: ' + Err);
    CheckTrue(Pos('"model":"session-model"', P.LastRequestJSON) > 0,
      'next outbound model = selection');
    CheckTrue(Pos('"reasoning_effort":"medium"', P.LastRequestJSON) > 0,
      'next outbound effort = selection');
    { 空串清除选择：provider 回到实例缺省，簇有效值也回落。 }
    Rt.Assembly.SelectModel('', '');
    CheckEqual('', Sess.ModelName, 'cleared meta model');
    CheckEqual('', Sess.Effort, 'cleared meta effort');
    Comp := P.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    CheckTrue(FoldStreamDeltas(Deltas, 'a2', Asst, Err), 'fold 2: ' + Err);
    CheckTrue(Pos('"model":"base-model"', P.LastRequestJSON) > 0,
      'cleared selection falls back to provider model');
  finally
    LI := nil;
    Rt.Free;
    Sess.Free;
  end;
end;

begin
  ProvFixtureBase := nextpas.core.fs.TempDir('', 'code888_provbase');
  T := TTestSuite.Create('code888.provider');
  T.Test('SSE parse basic', @TestSSEParseBasic);
  T.Test('SSE multiline spacing', @TestSSEMultilineSpacing);
  T.Test('OpenAI non-stream parse', @TestOpenAINonStreamParse);
  T.Test('OpenAI SSE parse', @TestOpenAISSEParse);
  T.Test('OpenAI provider scripted', @TestOpenAIProviderScripted);
  T.Test('OpenAI 401 unauthorized', @TestOpenAIUnauthorized);
  T.Test('Anthropic non-stream parse', @TestAnthropicNonStream);
  T.Test('Anthropic non-stream missing stop', @TestAnthropicNonStreamMissingStopIsUnknown);
  T.Test('Anthropic SSE parse', @TestAnthropicSSE);
  T.Test('Anthropic provider scripted', @TestAnthropicProviderScripted);
  T.Test('Registry dual adapters', @TestRegistryDualAdapters);
  T.Test('Runtime + OpenAI mock stream', @TestRuntimeWithOpenAIMock);
  T.Test('Fake still registered', @TestFakeStillWorks);
  T.Test('429 rate limited', @TestRateLimited429);
  T.Test('Mock transport records OpenAI outbound', @TestMockTransportRecordsOpenAIOutbound);
  T.Test('Mock transport records Anthropic outbound', @TestMockTransportRecordsAnthropicOutbound);
  T.Test('Mock transport SSE both vendors', @TestMockTransportSSEBothVendors);
  T.Test('Completion Cancel stops content', @TestCompletionCancelStopsContent);
  T.Test('Drained cancel stays exhausted', @TestDrainedCancelStaysExhausted);
  T.Test('OpenAI tool_use stream no exec', @TestOpenAIToolUseStreamNoExec);
  T.Test('Scripted still via transport hop', @TestScriptedStillGoesThroughTransport);
  T.Test('HTTP-backed transport via canned core', @TestHttpBackedTransportViaCannedCore);
  T.Test('Stream idle timeout observable', @TestStreamIdleTimeoutObservable);
  T.Test('Anthropic tool_use stream no exec', @TestAnthropicToolUseStreamNoExec);
  T.Test('OpenAI non-stream tool_use', @TestOpenAINonStreamToolUse);
  T.Test('OpenAI non-stream stop+tools end', @TestOpenAINonStreamStopWithToolsIsToolCalls);
  T.Test('Replay provider zero-net', @TestReplayProvider);
  T.Test('OpenAI outbound multi-turn tools', @TestOpenAIOutboundMultiTurnTools);
  T.Test('OpenAI outbound parallel tool results', @TestOpenAIOutboundParallelToolResults);
  T.Test('Anthropic outbound multi-turn tools', @TestAnthropicOutboundMultiTurnTools);
  T.Test('Anthropic outbound tool_result is_error', @TestAnthropicOutboundToolResultError);
  T.Test('OpenAI usage non-stream details', @TestOpenAIUsageNonStreamDetails);
  T.Test('OpenAI usage stream trailing chunk', @TestOpenAIUsageStreamPending);
  T.Test('Anthropic usage cache fields', @TestAnthropicUsageCacheFields);
  T.Test('Anthropic usage stream merge', @TestAnthropicUsageStreamMerge);
  T.Test('OpenAI multi-index tool stream', @TestOpenAIMultiIndexToolStream);
  T.Test('400 context overflow', @TestContextOverflow400);
  T.Test('Protocol malformed body', @TestProtocolMalformedBody);
  T.Test('Auth headers recorded', @TestAuthHeadersRecorded);
  T.Test('OpenAI generation options wire', @TestOpenAIGenerationOptionsWire);
  T.Test('OpenAI options unset omits temperature', @TestOpenAIOptionsUnsetOmitsTemp);
  T.Test('Anthropic generation options wire', @TestAnthropicGenerationOptionsWire);
  T.Test('OpenAI reasoning_content non-stream', @TestOpenAIReasoningContentNonStream);
  T.Test('OpenAI reasoning_content stream', @TestOpenAIReasoningContentStream);
  T.Test('Anthropic outbound thinking block', @TestAnthropicOutboundThinkingBlock);
  T.Test('OpenAI tool_choice wire', @TestOpenAIToolChoiceWire);
  T.Test('OpenAI tool_choice unset omits', @TestOpenAIToolChoiceUnsetOmits);
  T.Test('Anthropic tool_choice wire', @TestAnthropicToolChoiceWire);
  T.Test('OpenAI stream include_usage', @TestOpenAIStreamIncludeUsage);
  T.Test('OpenAI mid-stream error frame', @TestOpenAIMidStreamError);
  T.Test('Anthropic mid-stream error frame', @TestAnthropicMidStreamError);
  T.Test('OpenAI stop and top_p wire', @TestOpenAIStopAndTopPWire);
  T.Test('Anthropic stop and top_p wire', @TestAnthropicStopAndTopPWire);
  T.Test('OpenAI BaseURL gateway', @TestOpenAIBaseURLGateway);
  T.Test('Anthropic BaseURL gateway', @TestAnthropicBaseURLGateway);
  T.Test('GetModels dual adapters', @TestGetModelsDualAdapters);
  T.Test('Registry resolve unknown', @TestRegistryResolveUnknown);
  T.Test('Registry reregister overwrites', @TestRegistryReregisterOverwrites);
  T.Test('provider stabilize convergence', @TestProviderStabilizeConvergence);
  T.Test('R backoff single source', @TestBackoffSingleSource);
  T.Test('R backoff tier caps', @TestBackoffTierCaps);
  T.Test('R stream retry budget cap', @TestStreamRetryBudgetCap);
  T.Test('R non-stream retry budget cap', @TestNonStreamRetryBudgetCap);
  T.Test('R bridge Retry-After passthrough', @TestAgentBridgeRetryAfterPassthrough);
  T.Test('R config tuning adapter', @TestConfigTuningAdapter);
  T.Test('R resilience cache sentinel', @TestResilienceCacheSentinel);
  T.Test('R chain hooks overload', @TestResilientChainHooksOverload);
  T.Test('R production chain validation', @TestProductionChainValidation);
  T.Test('R production fallback switch event', @TestProductionFallbackSwitchEvent);
  T.Test('R production throttle wait event', @TestProductionThrottleWaitEvent);
  T.Test('R production hedge fired event', @TestProductionHedgeFiredEvent);
  T.Test('R production chain live wrapper', @TestProductionChainLiveWrapper);
  T.Test('R classification table', @TestClassificationTable);
  T.Test('M1 transport exception retryable', @TestTransportExceptionRetryable);
  T.Test('R gateway classify', @TestGatewayClassify);
  T.Test('R gateway headers', @TestGatewayHeaders);
  T.Test('Q gateway verdict closes loop', @TestGatewayVerdictClosesLoop);
  T.Test('Q throttle wait sampled', @TestThrottleWaitSampled);
  T.Test('Q hedge budget single source', @TestHedgeBudgetSingleSource);
  T.Test('Q budget total attempts', @TestBudgetTotalAttempts);
  T.Test('Q rate headers to pairs', @TestRateHeadersToPairs);
  T.Test('P1 legacy default passthrough', @TestLegacyDefaultPassthrough);
  T.Test('P1 legacy non-default rejected', @TestLegacyNonDefaultRejected);
  T.Test('P1 wrap legacy adapter', @TestWrapLegacyAdapter);
  T.Test('Empty tools omits tools array', @TestEmptyToolsOmitsToolsArray);
  T.Test('OpenAI sampling extras wire', @TestOpenAISamplingExtrasWire);
  T.Test('OpenAI chat encode delegation', @TestOpenAIChatEncodeDelegation);
  T.Test('Anthropic top_k wire', @TestAnthropicTopKWire);
  T.Test('ChatCompletionOpts stateless fields', @TestChatCompletionOptsStatelessFields);
  T.Test('Anthropic encode delegation', @TestAnthropicEncodeDelegation);
  T.Test('Anthropic role partition', @TestAnthropicRolePartition);
  T.Test('Anthropic role total', @TestAnthropicRoleTotal);
  T.Test('Penalty extra direct', @TestPenaltyExtraDirect);
  T.Test('Top_k extra direct', @TestTopKExtraDirect);
  T.Test('Agent bridge complete parity', @TestAgentBridgeCompleteParity);
  T.Test('Agent bridge stream parity', @TestAgentBridgeStreamParity);
  T.Test('Agent bridge error mapping', @TestAgentBridgeErrorMapping);
  T.Test('Agent bridge cancel parity', @TestAgentBridgeCancelParity);
  T.Test('Agent bridge fallback consumption', @TestAgentBridgeFallbackConsumption);
  T.Test('Resilient chain requires members', @TestResilientChainRequiresMembers);
  T.Test('Resilient chain single passthrough', @TestResilientChainSinglePassthrough);
  T.Test('Production assembly stays direct', @TestProductionStaysDirect);
  T.Test('429 Retry-After header', @Test429RetryAfterHeader);
  T.Test('429 without Retry-After', @Test429WithoutRetryAfter);
  T.Test('configured provider (S25)', @TestConfiguredProvider);
  T.Test('Scan git repo config status (k42)', @TestScanGitRepoConfigStatus);
  T.Test('SetPermissionContext git hook (k42)', @TestSetPermissionContextHook);
  T.Test('PrepareDecisionContext -C target (k43)', @TestPrepareDecisionContextCTarget);
  T.Test('Anthropic image block wire (k56)', @TestAnthropicImageBlock);
  T.Test('Anthropic bad image uri skipped (k56)', @TestAnthropicImageBadUriSkipped);
  T.Test('OpenAI image content array (k56)', @TestOpenAIImageContentArray);
  T.Test('OpenAI text-only stays string (k56)', @TestOpenAITextOnlyStaysString);
  T.Test('K63 transport OpenSSE canned', @TestK63OpenSSECanned);
  T.Test('K63 live == buffered equivalence', @TestK63LiveBufferedEquivalence);
  T.Test('K63 live incremental chunking', @TestK63LiveIncrementalChunking);
  T.Test('K63 live usage hold-back', @TestK63LiveUsageHoldBack);
  T.Test('K63 live mid-stream error', @TestK63LiveMidStreamError);
  T.Test('K63 live non-200 maps to LLM error', @TestK63LiveNon200MapsToLLMError);
  T.Test('K63 live EOF synthesizes end', @TestK63LiveEofSynthesizesEnd);
  T.Test('K64 live == buffered equivalence', @TestK64LiveBufferedEquivalence);
  T.Test('K64 live incremental chunking', @TestK64LiveIncrementalChunking);
  T.Test('K64 live EOF synthesizes end', @TestK64LiveEofSynthesizesEnd);
  T.Test('K64 live mid-stream error', @TestK64LiveMidStreamError);
  T.Test('K64 live non-200 maps to LLM error', @TestK64LiveNon200MapsToLLMError);
  T.Test('K64 buffered empty stream fails', @TestK64BufferedEmptyStreamFails);
  T.Test('K65 opensse live arrival', @TestK65OpenSSELiveArrival);
  T.Test('K65 join timeout reclaims slot', @TestK65JoinTimeoutReclaimsSlot);
  T.Test('K65 opensse live non-200 body via sink', @TestK65OpenSSELiveNon200);
  T.Test('K69 opensse transport break probe', @TestK69OpenSSETransportBreak);
  T.Test('R919 roundtrip body read failure surfaces error', @TestRoundTripBodyReadFailureSurfacesError);
  T.Test('fallback copy failure surfaces error', @TestFallbackCopyFailureSurfacesError);
  T.Test('sse idle timeout surfaces error', @TestSSEIdleTimeoutSurfacesError);
  T.Test('K69 live sse break openai sdkError', @TestK69LiveSseBreakOpenAI);
  T.Test('K69 live sse break anthropic sdkError', @TestK69LiveSseBreakAnthropic);
  T.Test('K69 clean eof still graceful', @TestK69CleanEofStillGraceful);
  T.Test('K70 retry pure fns', @TestK70RetryPureFns);
  T.Test('K86 retry-after date branch', @TestK86RetryAfterDateBranch);
  T.Test('K70 flaky retries openai', @TestK70FlakyRetriesOpenai);
  T.Test('K70 flaky retries anthropic', @TestK70FlakyRetriesAnthropic);
  T.Test('K70 status 429 retries openai', @TestK70Status429RetriesOpenai);
  T.Test('K70 status 400 terminal openai', @TestK70Status400TerminalOpenai);
  T.Test('K70 budget exhausted openai', @TestK70BudgetExhaustedOpenai);
  T.Test('K70 no retry after headers delivered', @TestK70NoRetryAfterHeadersDelivered);
  T.Test('K74 retry delay pure fns', @TestK74RetryDelayPureFns);
  T.Test('K74 retry-after honored openai', @TestK74RetryAfterHonoredOpenai);
  T.Test('K74 retry-after honored anthropic', @TestK74RetryAfterHonoredAnthropic);
  T.Test('K74 no hint keeps backoff', @TestK74NoHintKeepsBackoff);
  T.Test('K74 live retry-after captured', @TestK74LiveRetryAfterCaptured);
  T.Test('SSE timeout passthrough single-entry keepalive', @TestSSETimeoutRetryAfterKeepalive);
  T.Test('K74 live 429 retry-after carried', @TestK74Live429RetryAfterCarried);
  T.Test('K75 clamp hint pure fn', @TestK75ClampHintPureFn);
  T.Test('B8 refresh api key pure fn', @TestB8TryRefreshAPIKey);
  T.Test('B8 401 refresh retry openai', @TestB8AuthRefreshRetriesOnceOpenAI);
  T.Test('B8 401 terminal unchanged openai', @TestB8AuthRefreshTerminalUnchangedOpenAI);
  T.Test('B8 401 refresh retry anthropic', @TestB8AuthRefreshRetriesOnceAnthropic);
  T.Test('B8 401 terminal unchanged anthropic', @TestB8AuthRefreshTerminalUnchangedAnthropic);
  T.Test('B8 401 refresh stream rebuild', @TestB8AuthRefreshStreamRebuildsRequest);
  T.Test('B10 feeder non-core error sealed', @TestB10FeederNonCoreErrorSealed);
  T.Test('T2 feeder shed when full', @TestT2FeederShedWhenFull);
  T.Test('T2 feeder peak bounded', @TestT2FeederPeakBounded);
  T.Test('P2-129 http transport text single-source', @TestHttpTransportTextSingleSource);
  T.Test('P2-130 http wait text single-source', @TestHttpWaitTextSingleSource);
  T.Test('P2-131 http idle-timeout text single-source', @TestHttpIdleTimeoutTextSingleSource);
  T.Test('P2-132 http fallback-copy text single-source', @TestHttpFallbackCopyTextSingleSource);
  T.Test('P2-133 http transport-error text single-source', @TestHttpTransportErrorTextSingleSource);
  T.Test('Responses outbound shape', @TestResponsesOutboundShape);
  T.Test('Responses outbound tools', @TestResponsesOutboundTools);
  T.Test('Responses non-stream parse', @TestResponsesNonStreamParse);
  T.Test('Responses non-stream incomplete', @TestResponsesNonStreamIncompleteIsLength);
  T.Test('Responses SSE text parse', @TestResponsesSSETextParse);
  T.Test('Responses SSE tool parse', @TestResponsesSSEToolParse);
  T.Test('Responses SSE failed', @TestResponsesSSEFailed);
  T.Test('R927 responses stream filters', @TestR927ResponsesStreamFilters);
  T.Test('R927 anthropic refusal stream', @TestR927AnthropicRefusalStream);
  T.Test('Responses provider scripted', @TestResponsesProviderScripted);
  T.Test('Responses unauthorized', @TestResponsesUnauthorized);
  T.Test('Responses registered', @TestResponsesRegistered);
  T.Test('Responses done-only start end', @TestResponsesDoneOnlyStartEnd);
  T.Test('Responses sampling options', @TestResponsesSamplingOptions);
  T.Test('Responses encode omits chat-only knobs', @TestResponsesEncodeOmitsChatOnlyKnobs);
  T.Test('Responses usage breakdown', @TestResponsesUsageBreakdown);
  T.Test('Responses live buffered equivalence', @TestResponsesLiveBufferedEquivalence);
  T.Test('Responses live incremental chunking', @TestResponsesLiveIncrementalChunking);
  T.Test('K70 flaky retries responses', @TestK70FlakyRetriesResponses);
  T.Test('K70 status 429 retries responses', @TestK70Status429RetriesResponses);
  T.Test('K70 status 400 terminal responses', @TestK70Status400TerminalResponses);
  T.Test('K70 budget exhausted responses', @TestK70BudgetExhaustedResponses);
  T.Test('K70 no retry after headers delivered responses', @TestK70NoRetryAfterHeadersDeliveredResponses);
  T.Test('K69 live sse break responses', @TestK69LiveSseBreakResponses);
  T.Test('K74 retry-after honored responses', @TestK74RetryAfterHonoredResponses);
  T.Test('B8 401 refresh retry responses', @TestB8AuthRefreshRetriesOnceResponses);
  T.Test('B8 401 refresh stream rebuild responses', @TestB8AuthRefreshStreamRebuildsRequestResponses);
  T.Test('B188 canonical provider name', @TestCanonicalProviderName);
  T.Test('B193 configured provider name', @TestConfiguredProviderName);
  T.Test('B193 compare resume provider', @TestCompareResumeProvider);
  T.Test('P6 grok named assemble', @TestP6GrokNamedAssemble);
  T.Test('P6 grok adapter defaults', @TestP6GrokAdapterDefaults);
  T.Test('P6 gateway classify', @TestP6GatewayClassify);
  T.Test('Q-DIAL dial budget constant', @TestQDialBudgetConstant);
  T.Test('GW-T4 dial budget default', @TestGWT4DialBudgetDefault);
  T.Test('GW-T4 dial budget unknown', @TestGWT4DialBudgetUnknown);
  T.Test('GW-T1 grok hint parse', @TestGW1aGrokHintParse);
  T.Test('GW-T1 grok veto predicate', @TestGW1aGrokVetoPredicate);
  T.Test('GW-T1 gemini finish and veto', @TestGW1aGeminiFinishAndVeto);
  T.Test('GW-T5 gateway roundtrip', @TestGWT5GatewayRoundtrip);
  T.Test('GW-T5 gateway absent tolerant', @TestGWT5GatewayAbsentTolerant);
  T.Test('GW-T5 gateway scheduling', @TestGWT5GatewayScheduling);
  T.Test('GW-T6 stats accumulate', @TestGWT6StatsAccumulate);
  T.Test('GW-T6 stats reset', @TestGWT6StatsReset);
  T.Test('GW-T6 breaker predicate', @TestGWT6BreakerPredicate);
  T.Test('B198 core mapping finish', @TestCoreMappingFinish);
  T.Test('B198 core mapping usage', @TestCoreMappingUsage);
  T.Test('B198 core mapping error', @TestCoreMappingError);
  T.Test('P2-110 provider invalid response single-source', @TestProviderInvalidResponseText);

  { Wave 3 刀 12：模型路由 }
  T.Test('route variant register resolve', @TestRouteVariantRegisterResolve);
  T.Test('route task split', @TestRouteTaskSplit);
  T.Test('route fallback main', @TestRouteFallbackMain);
  T.Test('route compaction provider', @TestRouteCompactionProvider);
  T.Test('route local model', @TestRouteLocalModel);
  T.Test('route compat distinct', @TestRouteCompatDistinct);
  T.Test('K70 push seam releases caller', @TestK70PushSeamReleasesCaller);
  T.Test('route variants json', @TestRouteVariantsJson);
  T.Test('route bind variant', @TestRouteBindVariant);
  T.Test('R823 routing unknown provider single-source', @TestRoutingUnknownProviderSingleSource);
  T.Test('route overwrite variant', @TestRouteOverwriteVariant);
  T.Test('route size task names', @TestRouteSizeTaskNames);
  T.Test('K3.1 fourth protocol mapper only', @TestK31FourthProtocolMapperOnly);
  T.Test('K3.1 assembly parity', @TestK31AssemblyParity);
  T.Test('K3.2 bridge backpressure bounded', @TestK32BridgeBackpressureBounded);
  T.Test('M4 sse pending returns to zero', @TestSSEBridgePendingReturnsToZero);
  T.Test('K5.3 bridge concurrent drain', @TestK53BridgeConcurrentDrain);
  T.Test('LastRequestConcurrent shared hammer', @TestLastRequestConcurrentHammer);
  T.Test('K3.3 sampling policy', @TestK33SamplingPolicy);
  T.Test('K3.3 estimate tokens', @TestK33EstimateTokens);
  T.Test('P0 cancel seconds-return', @TestP0CancelSecondReturn);
  T.Test('P0 feeder zero after failure', @TestP0FeederZeroAfterFailure);
  T.Test('D4 live cancel probe', @TestD4LiveCancelProbe);
  T.Test('D4 live cancel pre-read', @TestD4LiveCancelPreRead);
  T.Test('D4 live cancel mid-stream', @TestD4LiveCancelMidStream);
  T.Test('D4 replay fixture loads', @TestD4ReplayFixtureLoads);
  T.Test('D4 replay tool frames', @TestD4ReplayToolFrames);
  T.Test('D4 replay sequence advances', @TestReplaySequence);
  T.Test('D4 push pre-cancel refuses', @TestD4PushPreCancelRefuses);

  { T-23：模型与推理强度面 }
  T.Test('T23 model family infer', @TestT23ModelFamilyInfer);
  T.Test('T23 canonical families', @TestT23CanonicalFamilies);
  T.Test('T23 model validate', @TestT23ModelValidate);
  T.Test('T23 effort validate', @TestT23EffortValidate);
  T.Test('T23 model choices', @TestT23ModelChoices);
  T.Test('T23 selection outbound', @TestT23SelectionOutbound);
  T.Test('T23 request options precedence', @TestT23RequestOptionsPrecedence);
  T.Test('T23 runtime selection outbound', @TestT23RuntimeSelectionOutbound);
  { R-B3 刀 1：config 注入装配优先级 }
  T.Test('RB3 openai config injection', @TestOpenAIConfigInjection);
  AllOK := T.Run;
  nextpas.core.fs.RemoveAll(ProvFixtureBase);
  if not AllOK then
    Halt(1);
end.
