{**
 * B198 R1: core.agent 值词汇桥（终端 shaping 三件：finish/usage/error）。
 *
 * 纯映射，无 IO、无协议逻辑；按名映射，永不 Ord() 直转——两边同名枚举
 * 序不同（role/fr/kind 皆然），直转即静默错位。
 * 消费方：R3 逐家采用（core 解码输出 → code888 fold 输入）。
 * 有损腿见各函数注释；调用方以前置 delta Kind 为准。
 * 禁止 uses FPC RTL。
 *}

{$mode objfpc}{$H+}

unit code888.provider.coremapping;

interface

uses
  nextpas.core.agent.base, { core 值侧一律单元全限定；裸名归 code888 词表 }
  nextpas.core.agent.client.openai.decode,
  nextpas.core.exception,
  code888.protocol,
  code888.provider;

{ core finish → code888 finish（frNone→frUnknown 缺省收敛；其余按名）。 }
function CoreFinishToCode888Finish(
  const ACore: nextpas.core.agent.base.TFinishReason): TFinishReason;
{ core usage → code888 usage + HasUsage（HasUsage := Known；未知腿落 0，
  语义变化显式：core 零值仍 Known，code888 侧以 HasUsage 为准；
  Total := Input + Output 顶层两腿（breakdown 系子集不另加，防双计；
  上游 total verbatim 经 core 解码舍去——core TTokenUsage 无 total 位，
  后续反哺候选）；
  NonCached := Input - CacheRead（两腿皆知且 Input >= CacheRead，
  否则 0，与旧 MapOpenAIUsage 同口径）。 }
procedure CoreUsageToCode888Usage(
  const ACore: nextpas.core.agent.base.TTokenUsage;
  out AUsage: TTokenUsage; out AHasUsage: Boolean);
{ core 错误码 → code888 错误码（transport/timeout/server 合并为 transport；
  invalid/notfound/config/toolfail/budget/none 全落 other 有损收敛；
  aecNone 永不进本函数——调用方以 sdkError Kind 为前置）。 }
function CoreErrorToLLMCode(
  const ACore: nextpas.core.agent.base.TAgentErrorCode): TLLMErrorCode;
{ core OpenAI 非流消息 → code888 非流 delta 序列（R3 首刀载体）：
  thinking 先于 text（与现形一致）；工具调用展开为起止三元组；
  尾帧 carry finish + usage。Id/Model/ExtraJson 无 code888 载体，舍去。 }
procedure CoreMessageToCode888NonStreamDeltas(
  const ACore: nextpas.core.agent.base.TMessage;
  out Acc: TStreamDeltaArray);
{ core OpenAI 非流解码一站式（R3）：成功体走 core 单一真相源；
  协议违例转 False + 短 Err（fail-closed，不抛）。调用方保留
  error 信封预检（其 sdkError 形与现形一致）。 }
function CoreDecodeOpenAINonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;

implementation

function CoreFinishToCode888Finish(
  const ACore: nextpas.core.agent.base.TFinishReason): TFinishReason;
begin
  case ACore of
    nextpas.core.agent.base.frStop:
      Result := frStop;
    nextpas.core.agent.base.frLength:
      Result := frLength;
    nextpas.core.agent.base.frToolCalls:
      Result := frToolCalls;
    nextpas.core.agent.base.frContentFilter:
      Result := frContentFilter;
  else
    Result := frUnknown;
  end;
end;

procedure CoreUsageToCode888Usage(
  const ACore: nextpas.core.agent.base.TTokenUsage;
  out AUsage: TTokenUsage; out AHasUsage: Boolean);

  function KnownOrZero(AValue: Int64): Int64;
  begin
    if AValue = nextpas.core.agent.base.CUsageUnknown then
      Result := 0
    else
      Result := AValue;
  end;

begin
  AHasUsage := ACore.Known;
  AUsage.InputTokens := KnownOrZero(ACore.InputTokens);
  AUsage.OutputTokens := KnownOrZero(ACore.OutputTokens);
  AUsage.TotalTokens := AUsage.InputTokens + AUsage.OutputTokens;
  AUsage.NonCachedInputTokens := 0;
  AUsage.CacheReadInputTokens := KnownOrZero(ACore.CacheReadInputTokens);
  AUsage.CacheWriteInputTokens := KnownOrZero(ACore.CacheWriteInputTokens);
  AUsage.ReasoningTokens := KnownOrZero(ACore.ReasoningTokens);
  if (ACore.InputTokens <> nextpas.core.agent.base.CUsageUnknown) and
    (ACore.CacheReadInputTokens <> nextpas.core.agent.base.CUsageUnknown) and
    (ACore.InputTokens >= ACore.CacheReadInputTokens) then
    AUsage.NonCachedInputTokens :=
      ACore.InputTokens - ACore.CacheReadInputTokens;
end;

function CoreErrorToLLMCode(
  const ACore: nextpas.core.agent.base.TAgentErrorCode): TLLMErrorCode;
begin
  case ACore of
    nextpas.core.agent.base.aecAuthentication:
      Result := lecUnauthorized;
    nextpas.core.agent.base.aecRateLimited:
      Result := lecRateLimited;
    nextpas.core.agent.base.aecContextOverflow:
      Result := lecContextOverflow;
    nextpas.core.agent.base.aecProtocol:
      Result := lecProtocolMalformed;
    nextpas.core.agent.base.aecCancelled:
      Result := lecCancelled;
    nextpas.core.agent.base.aecTransport,
    nextpas.core.agent.base.aecTimeout,
    nextpas.core.agent.base.aecServer:
      Result := lecTransport;
  else
    Result := lecOther;
  end;
end;

procedure CoreMessageToCode888NonStreamDeltas(
  const ACore: nextpas.core.agent.base.TMessage;
  out Acc: TStreamDeltaArray);
var
  I, J, N: Integer;
  D: TStreamDelta;
  U: TTokenUsage;
  HasU: Boolean;

  procedure Push(const AD: TStreamDelta);
  begin
    if N = Length(Acc) then
      if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
    Acc[N] := AD;
    Inc(N);
  end;

begin
  Acc := nil;
  N := 0;
  for I := 0 to High(ACore.Parts) do
    if (ACore.Parts[I].Kind = nextpas.core.agent.base.pkThinking) and
      (ACore.Parts[I].Text <> '') then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkThinkingDelta;
      D.Text := ACore.Parts[I].Text;
      Push(D);
    end;
  for I := 0 to High(ACore.Parts) do
    if (ACore.Parts[I].Kind = nextpas.core.agent.base.pkText) and
      (ACore.Parts[I].Text <> '') then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkTextDelta;
      D.Text := ACore.Parts[I].Text;
      Push(D);
    end;
  J := 0;
  for I := 0 to High(ACore.Parts) do
    if ACore.Parts[I].Kind = nextpas.core.agent.base.pkToolCall then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseStart;
      D.ToolId := ACore.Parts[I].ToolCallId;
      D.ToolName := ACore.Parts[I].ToolName;
      D.ToolIndex := J;
      Push(D);
      if ACore.Parts[I].ArgumentsJson <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseDelta;
        D.ToolId := ACore.Parts[I].ToolCallId;
        D.ToolName := ACore.Parts[I].ToolName;
        D.ToolIndex := J;
        D.ToolArgsFrag := ACore.Parts[I].ArgumentsJson;
        Push(D);
      end;
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := ACore.Parts[I].ToolCallId;
      D.ToolName := ACore.Parts[I].ToolName;
      D.ToolIndex := J;
      D.ToolInput := TOwnedJson(ACore.Parts[I].ArgumentsJson);
      Push(D);
      Inc(J);
    end;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := CoreFinishToCode888Finish(ACore.FinishReason);
  D.Done := True;
  CoreUsageToCode888Usage(ACore.Usage, U, HasU);
  D.Usage := U;
  D.HasUsage := HasU;
  Push(D);
  SetLength(Acc, N);
end;

function CoreDecodeOpenAINonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;
var
  CoreMsg: nextpas.core.agent.base.TMessage;
begin
  Result := False;
  Err := '';
  Acc := nil;
  try
    nextpas.core.agent.client.openai.decode.DecodeOpenAIResponse(ABody, CoreMsg);
  except
    on E: Exception do
    begin
      Err := 'openai invalid response: ' + E.Message;
      Exit;
    end;
  end;
  CoreMessageToCode888NonStreamDeltas(CoreMsg, Acc);
  Result := True;
end;

end.
