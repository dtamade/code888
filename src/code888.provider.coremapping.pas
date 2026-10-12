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
  nextpas.core.agent.client.anthropic.decode,
  nextpas.core.agent.client.openai.responses.decode,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.protocol,
  code888.provider;

const
  { P2-110 非法响应后缀叶常量唯一文本环（` invalid response: `；
    三家非流解码 except 腿同词消费，门测同词钉住）。 }
  kProviderInvalidResponseSuffix = ' invalid response: ';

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
  尾帧 carry finish + usage。Id/Model 无 code888 载体，舍去。 }
procedure CoreMessageToCode888NonStreamDeltas(
  const ACore: nextpas.core.agent.base.TMessage;
  out Acc: TStreamDeltaArray);
{ core OpenAI 非流解码一站式（R3）：成功体走 core 单一真相源；
  协议违例转 False + 短 Err（fail-closed，不抛）。调用方保留
  error 信封预检（其 sdkError 形与现形一致）。 }
function CoreDecodeOpenAINonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;
{ core usage → code888 usage（anthropic 家系：input 腿即非缓存部分，
  Input = 三腿和，与旧 MapAnthropicUsage 同口径；Total 取顶层和；
  anthropic 不拆 reasoning，恒 0）。 }
procedure CoreAnthropicUsageToCode888Usage(
  const ACore: nextpas.core.agent.base.TTokenUsage;
  out AUsage: TTokenUsage; out AHasUsage: Boolean);
{ core Anthropic 非流解码一站式（R3a）：成功体走 core 单一真相源；
  协议违例转 False + 短 Err（fail-closed，不抛）。
  收敛差：缺 stop_reason 不再读 stop；refusal 进 contentfilter；
  thinking 签名无 code888 载体，舍去（与现形剥离一致）；
  usage 缺键即无用量（空对象按 core 未知口径，亦无用量）。 }
function CoreDecodeAnthropicNonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;
{ core Responses 非流解码一站式（R3b）：成功体走 core 单一真相源；
  协议违例转 False + 短 Err（fail-closed，不抛）。
  收敛差：incomplete 进 length（旧误读 stop）；refusal 按 core 口径舍去
  （无 code888 载体）；reasoning 摘要透出 thinking；
  工具序号改工具序（旧取 output 下标）；无 input 的 tool_call 违例。
  用量明细覆盖见 OverlayResponsesUsageDetails。 }
function CoreDecodeResponsesNonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;
{ P2-110 非法响应文面单源（`openai/anthropic/responses invalid response: <msg>`
  在三家非流解码 except 腿手写，改词须三改；此处叶常量唯一文本环 + 纯函数，
  三腿同词消费，门测同词钉住）。 }
function ProviderInvalidResponseText(const AVendor, AMsg: string): string;

implementation

{ P2-110 非法响应文面纯函数（叶常量唯一文本环） }
function ProviderInvalidResponseText(const AVendor, AMsg: string): string;
begin
  Result := AVendor + kProviderInvalidResponseSuffix + AMsg;
end;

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

function KnownOrZero(AValue: Int64): Int64;
begin
  if AValue = nextpas.core.agent.base.CUsageUnknown then
    Result := 0
  else
    Result := AValue;
end;

procedure CoreUsageToCode888Usage(
  const ACore: nextpas.core.agent.base.TTokenUsage;
  out AUsage: TTokenUsage; out AHasUsage: Boolean);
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

procedure CoreAnthropicUsageToCode888Usage(
  const ACore: nextpas.core.agent.base.TTokenUsage;
  out AUsage: TTokenUsage; out AHasUsage: Boolean);
begin
  AHasUsage := ACore.Known;
  AUsage.NonCachedInputTokens := KnownOrZero(ACore.InputTokens);
  AUsage.CacheReadInputTokens := KnownOrZero(ACore.CacheReadInputTokens);
  AUsage.CacheWriteInputTokens := KnownOrZero(ACore.CacheWriteInputTokens);
  AUsage.InputTokens := AUsage.NonCachedInputTokens +
    AUsage.CacheReadInputTokens + AUsage.CacheWriteInputTokens;
  AUsage.OutputTokens := KnownOrZero(ACore.OutputTokens);
  AUsage.TotalTokens := AUsage.InputTokens + AUsage.OutputTokens;
  AUsage.ReasoningTokens := 0;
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

procedure AppendCorePartsDeltas(
  const AParts: nextpas.core.agent.base.TPartArray;
  var Acc: TStreamDeltaArray; var N: Integer);
var
  I, J: Integer;
  D: TStreamDelta;

  procedure Push(const AD: TStreamDelta);
  begin
    if N = Length(Acc) then
      if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
    Acc[N] := AD;
    Inc(N);
  end;

begin
  for I := 0 to High(AParts) do
    if (AParts[I].Kind = nextpas.core.agent.base.pkThinking) and
      (AParts[I].Text <> '') then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkThinkingDelta;
      D.Text := AParts[I].Text;
      Push(D);
    end;
  for I := 0 to High(AParts) do
    if (AParts[I].Kind = nextpas.core.agent.base.pkText) and
      (AParts[I].Text <> '') then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkTextDelta;
      D.Text := AParts[I].Text;
      Push(D);
    end;
  J := 0;
  for I := 0 to High(AParts) do
    if AParts[I].Kind = nextpas.core.agent.base.pkToolCall then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseStart;
      D.ToolId := AParts[I].ToolCallId;
      D.ToolName := AParts[I].ToolName;
      D.ToolIndex := J;
      Push(D);
      if AParts[I].ArgumentsJson <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseDelta;
        D.ToolId := AParts[I].ToolCallId;
        D.ToolName := AParts[I].ToolName;
        D.ToolIndex := J;
        D.ToolArgsFrag := AParts[I].ArgumentsJson;
        Push(D);
      end;
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := AParts[I].ToolCallId;
      D.ToolName := AParts[I].ToolName;
      D.ToolIndex := J;
      D.ToolInput := TOwnedJson(AParts[I].ArgumentsJson);
      Push(D);
      Inc(J);
    end;
end;

procedure CloseNonStreamDeltas(var Acc: TStreamDeltaArray; var N: Integer;
  AFinish: TFinishReason; const AU: TTokenUsage; AHasU: Boolean);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := AFinish;
  D.Done := True;
  D.Usage := AU;
  D.HasUsage := AHasU;
  if N = Length(Acc) then
    if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
  Acc[N] := D;
  Inc(N);
  SetLength(Acc, N);
end;

procedure CoreMessageToCode888NonStreamDeltas(
  const ACore: nextpas.core.agent.base.TMessage;
  out Acc: TStreamDeltaArray);
var
  N: Integer;
  U: TTokenUsage;
  HasU: Boolean;
begin
  Acc := nil;
  N := 0;
  AppendCorePartsDeltas(ACore.Parts, Acc, N);
  CoreUsageToCode888Usage(ACore.Usage, U, HasU);
  CloseNonStreamDeltas(Acc, N, CoreFinishToCode888Finish(ACore.FinishReason),
    U, HasU);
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
      Err := ProviderInvalidResponseText('openai', E.Message);
      Exit;
    end;
  end;
  CoreMessageToCode888NonStreamDeltas(CoreMsg, Acc);
  Result := True;
end;

function UsageObjectPresent(const ABody: string): Boolean;
var
  Doc: IJsonDocument;
begin
  Doc := JsonParse(ABody);
  Result := (not Doc.HasError) and Doc.Root.IsObject and
    Doc.Root.Get('usage').IsObject;
end;

{ Responses 用量明细覆盖（单数键）：core FillUsageResponses 误读复数键，
  修好前由桥按厂商形状补齐；只填命中的腿（CUsageUnknown 语义保持）。
  AUsagePresent 回原文 usage 键有无（缺键即无用量的另一半判定）。 }
procedure OverlayResponsesUsageDetails(const ABody: string;
  var AUsage: nextpas.core.agent.base.TTokenUsage;
  out AFound, AUsagePresent: Boolean);
var
  Doc: IJsonDocument;
  LU, LD, LV: TJsonValue;
begin
  AFound := False;
  AUsagePresent := False;
  Doc := JsonParse(ABody);
  if Doc.HasError or (not Doc.Root.IsObject) then
    Exit;
  LU := Doc.Root.Get('usage');
  if not LU.IsObject then
    Exit;
  AUsagePresent := True;
  LD := LU.Get('input_token_details');
  if LD.IsObject then
  begin
    LV := LD.Get('cached_tokens');
    if LV.IsInt then
    begin
      AUsage.CacheReadInputTokens := LV.AsInt;
      AFound := True;
    end;
  end;
  LD := LU.Get('output_token_details');
  if LD.IsObject then
  begin
    LV := LD.Get('reasoning_tokens');
    if LV.IsInt then
    begin
      AUsage.ReasoningTokens := LV.AsInt;
      AFound := True;
    end;
  end;
end;

function CoreDecodeAnthropicNonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;
var
  CoreMsg: nextpas.core.agent.base.TMessage;
  U: TTokenUsage;
  HasU: Boolean;
  N: Integer;
begin
  Result := False;
  Err := '';
  Acc := nil;
  try
    nextpas.core.agent.client.anthropic.decode.DecodeAnthropicResponse(ABody, CoreMsg);
  except
    on E: Exception do
    begin
      Err := ProviderInvalidResponseText('anthropic', E.Message);
      Exit;
    end;
  end;
  N := 0;
  AppendCorePartsDeltas(CoreMsg.Parts, Acc, N);
  CoreAnthropicUsageToCode888Usage(CoreMsg.Usage, U, HasU);
  CloseNonStreamDeltas(Acc, N, CoreFinishToCode888Finish(CoreMsg.FinishReason),
    U, HasU and UsageObjectPresent(ABody));
  Result := True;
end;

function CoreDecodeResponsesNonStream(const ABody: string;
  out Acc: TStreamDeltaArray; out Err: string): Boolean;
var
  CoreMsg: nextpas.core.agent.base.TMessage;
  CoreU: nextpas.core.agent.base.TTokenUsage;
  U: TTokenUsage;
  HasU, OverlayFound, UsagePresent: Boolean;
  N: Integer;
begin
  Result := False;
  Err := '';
  Acc := nil;
  try
    nextpas.core.agent.client.openai.responses.decode.DecodeResponsesResponse(ABody, CoreMsg);
  except
    on E: Exception do
    begin
      Err := ProviderInvalidResponseText('responses', E.Message);
      Exit;
    end;
  end;
  CoreU := CoreMsg.Usage;
  OverlayResponsesUsageDetails(ABody, CoreU, OverlayFound, UsagePresent);
  CoreUsageToCode888Usage(CoreU, U, HasU);
  N := 0;
  AppendCorePartsDeltas(CoreMsg.Parts, Acc, N);
  CloseNonStreamDeltas(Acc, N, CoreFinishToCode888Finish(CoreMsg.FinishReason),
    U, (HasU or OverlayFound) and UsagePresent);
  Result := True;
end;

end.
