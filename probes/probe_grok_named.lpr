program probe_grok_named;
{ P6 T-P2/T-P6/T-P8 一次性探针：grok 具名装配 + 默认址 + 别名折叠 +
  判定优先级 + 网关两家纯面。验证后删除，不进门测。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.os.env,
  code888.protocol,
  code888.provider,
  code888.provider.transport,
  code888.provider.grok,
  code888.provider.assemble,
  code888.provider.gateway;

var
  Fails: Integer = 0;

procedure Check(ACond: Boolean; const AName: string);
begin
  if ACond then
    WriteLn('ok: ', AName)
  else
  begin
    Inc(Fails);
    WriteLn('FAIL: ', AName);
  end;
end;

procedure CheckEq(const AExp, AGot, AName: string);
begin
  Check(AExp = AGot, AName + ' (exp="' + AExp + '" got="' + AGot + '")');
end;

var
  P: TGrokProvider;
  LP: TLLMProvider;
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: TStreamDeltaArray;
  D: TStreamDelta;
  N, I: Integer;
  HasThinking: Boolean;
  Req: TLLMHttpRequest;
  OldClaude, OldGemini, OldGrok, OldOpenAI, OldProv: string;
  Raised: Boolean;
begin
  { 别名折叠 }
  CheckEq('grok', CanonicalProviderName('xai'), 'xai folds to grok');
  CheckEq('grok', CanonicalProviderName('XAI'), 'XAI case folds to grok');
  CheckEq('grok', CanonicalProviderName('grok'), 'grok stable');
  CheckEq('gemini', CanonicalProviderName('GEMINI'), 'gemini fold');
  CheckEq('openai_compat', CanonicalProviderName('openai'), 'openai stable');

  { 判定优先级：claude → gemini → grok → openai → fake }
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
    CheckEq('fake', ConfiguredProviderName, 'no keys fake');
    SetEnv('CODE888_OPENAI_API_KEY', 'k');
    CheckEq('openai_compat', ConfiguredProviderName, 'openai key compat');
    SetEnv('CODE888_GROK_API_KEY', 'k');
    CheckEq('grok', ConfiguredProviderName, 'grok beats openai');
    SetEnv('CODE888_GEMINI_API_KEY', 'k');
    CheckEq('gemini', ConfiguredProviderName, 'gemini beats grok');
    SetEnv('CODE888_CLAUDE_API_KEY', 'k');
    CheckEq('anthropic', ConfiguredProviderName, 'claude beats gemini');
    UnsetEnv('CODE888_CLAUDE_API_KEY');
    UnsetEnv('CODE888_GEMINI_API_KEY');
    UnsetEnv('CODE888_OPENAI_API_KEY');
    CheckEq('grok', ConfiguredProviderName, 'grok key alone');
    { 命名装配：缺 key fail-closed 点名 env }
    UnsetEnv('CODE888_GROK_API_KEY');
    Raised := False;
    try
      ResolveNamedProvider('grok');
    except
      on E: EInvalidArgument do
        Raised := True;
    end;
    Check(Raised, 'grok missing key fail-closed');
    Raised := False;
    try
      ResolveNamedProvider('gemini');
    except
      on E: EInvalidArgument do
        Raised := True;
    end;
    Check(Raised, 'gemini missing key fail-closed');
    Raised := False;
    try
      ResolveNamedProvider('bogus');
    except
      on E: EInvalidArgument do
        Raised := True;
    end;
    Check(Raised, 'bogus still unknown');
    { 命名装配：有点名 key → 活实例；xai 别名等价 }
    SetEnv('CODE888_GROK_API_KEY', 'k');
    LP := ResolveNamedProvider('grok');
    Check(LP <> nil, 'named grok assembles');
    LP := ResolveNamedProvider('xai');
    Check(LP <> nil, 'alias xai assembles');
    SetEnv('CODE888_GEMINI_API_KEY', 'k');
    LP := ResolveNamedProvider('gemini');
    Check(LP <> nil, 'named gemini assembles');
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
  end;
  ClearProviderRegistry;

  { 默认址 + 入站 thinking + 出站线址 }
  P := TGrokProvider.Create('grok-beta');
  try
    CheckEq('https://api.x.ai/v1', P.BaseURL, 'grok default base');
    P.SetAPIKey('sk-test');
    P.SetStream(False);
    P.SetScriptedResponse(200,
      '{"choices":[{"message":{"content":"hi",' +
      '"reasoning_content":"let me think"},"finish_reason":"stop"}],' +
      '"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}');
    SetLength(Msgs, 1);
    Msgs[0] := MakeTextMessage('u', mrUser, 'hi');
    SetLength(Tools, 0);
    Comp := P.ChatCompletion(Msgs, Tools);
    N := 0;
    HasThinking := False;
    SetLength(Deltas, 0);
    while Comp.NextDelta(D) do
    begin
      if N = Length(Deltas) then
        if Length(Deltas) = 0 then SetLength(Deltas, 8)
        else SetLength(Deltas, Length(Deltas) * 2);
      Deltas[N] := D;
      Inc(N);
      if D.Kind = sdkThinkingDelta then
        HasThinking := True;
    end;
    Check(HasThinking, 'reasoning_content inbound thinking');
    Check(N > 0, 'deltas produced');
    Req := P.GetLastRequest;
    CheckEq('https://api.x.ai/v1/chat/completions', Req.URL, 'grok wire url');
    CheckEq('POST', Req.Method, 'grok wire method');
  finally
    P.Free;
  end;
  ClearProviderRegistry;

  { 网关两家纯面 }
  Check(Ord(ClassifyGeminiError('STOP', '')) = Ord(frStop), 'gemini STOP');
  Check(Ord(ClassifyGeminiError('MAX_TOKENS', '')) = Ord(frLength), 'gemini MAX_TOKENS');
  Check(Ord(ClassifyGeminiError('SAFETY', '')) = Ord(frContentFilter), 'gemini SAFETY');
  Check(Ord(ClassifyGeminiError('RECITATION', '')) = Ord(frContentFilter), 'gemini RECITATION');
  Check(Ord(ClassifyGeminiError('BLOCKLIST', '')) = Ord(frContentFilter), 'gemini BLOCKLIST');
  Check(Ord(ClassifyGeminiError('MALFORMED_FUNCTION_CALL', '')) = Ord(frError), 'gemini MALFORMED');
  Check(Ord(ClassifyGeminiError('STOP', 'SAFETY')) = Ord(frContentFilter), 'gemini blockReason veto');
  Check(Ord(ClassifyGeminiError('IMAGE_OTHER', '')) = Ord(frUnknown), 'gemini unmapped unknown');
  Check(not ClassifyGrokError(True, 0), 'grok should_retry=false vetoes');
  Check(ClassifyGrokError(True, -1), 'grok absent hint follows status');
  Check(ClassifyGrokError(True, 1), 'grok true hint retryable');
  Check(not ClassifyGrokError(False, -1), 'grok terminal stays');

  if Fails = 0 then
    WriteLn('PROBE ALL PASS')
  else
    WriteLn('PROBE FAILURES: ', Fails);
  if Fails <> 0 then
    Halt(1);
end.
