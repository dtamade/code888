program test_provider;
{**
 * provider 模块门测 — D28 / Phase 2：SSE 解析 + openai_compat + anthropic mock。
 * 默认无公网。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.provider,
  code888.provider.fake,
  code888.provider.sse,
  code888.provider.transport,
  code888.provider.http,
  code888.provider.openai,
  code888.provider.anthropic,
  code888.provider.replay,
  code888.runtime,
  code888.session,
  nextpas.core.http.base,
  nextpas.core.http.intf;

var
  T: TTestSuite;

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
  CheckEqual(Int64(5), Acc[1].Usage.TotalTokens, 'total');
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
end;

procedure TestAnthropicNonStream;
var
  Body: string;
  Acc: TStreamDeltaArray;
  Err: string;
begin
  Body :=
    '{"content":[{"type":"text","text":"hello-claude"}],"stop_reason":"end_turn",' +
    '"usage":{"input_tokens":1,"output_tokens":2}}';
  CheckTrue(ParseAnthropicNonStream(Body, Acc, Err), 'parse: ' + Err);
  CheckEqual('hello-claude', Acc[0].Text, 'text');
  CheckEqual(Ord(sdkMessageEnd), Ord(Acc[High(Acc)].Kind), 'end');
  CheckEqual(Ord(frStop), Ord(Acc[High(Acc)].FinishReason), 'end_turn→stop');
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
  CheckTrue(Pos('"stream":false', Req.Body) > 0, 'stream false');
  CheckTrue(Pos('ping-oa', Req.Body) > 0, 'user in body');
  CheckTrue(Pos('gpt-mock', Req.Body) > 0, 'model in body');
  CheckEqual('Bearer sk-secret', FindLLMHeader(Req.Headers, 'Authorization'),
    'auth header');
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
  CheckTrue(Pos('"stream":false', Req.Body) > 0, 'stream false');
  CheckEqual('ak-secret', FindLLMHeader(Req.Headers, 'x-api-key'), 'x-api-key');
  CheckTrue(FindLLMHeader(Req.Headers, 'anthropic-version') <> '', 'version hdr');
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
  { partial_json 拼接 {"a": + 9} → {"a":9}（Fold 校验合法 JSON） }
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
  { Fold 门：ToolInput 进入 message，非 {} }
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
end;

begin
  T := TTestSuite.Create('code888.provider');
  T.Test('SSE parse basic', @TestSSEParseBasic);
  T.Test('OpenAI non-stream parse', @TestOpenAINonStreamParse);
  T.Test('OpenAI SSE parse', @TestOpenAISSEParse);
  T.Test('OpenAI provider scripted', @TestOpenAIProviderScripted);
  T.Test('OpenAI 401 unauthorized', @TestOpenAIUnauthorized);
  T.Test('Anthropic non-stream parse', @TestAnthropicNonStream);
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
  T.Test('OpenAI tool_use stream no exec', @TestOpenAIToolUseStreamNoExec);
  T.Test('Scripted still via transport hop', @TestScriptedStillGoesThroughTransport);
  T.Test('HTTP-backed transport via canned core', @TestHttpBackedTransportViaCannedCore);
  T.Test('Stream idle timeout observable', @TestStreamIdleTimeoutObservable);
  T.Test('Anthropic tool_use stream no exec', @TestAnthropicToolUseStreamNoExec);
  T.Test('OpenAI non-stream tool_use', @TestOpenAINonStreamToolUse);
  T.Test('Replay provider zero-net', @TestReplayProvider);
  if not T.Run then
    Halt(1);
end.
