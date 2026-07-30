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
  code888.provider.openai,
  code888.provider.anthropic,
  code888.runtime,
  code888.session;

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
  if not T.Run then
    Halt(1);
end.
