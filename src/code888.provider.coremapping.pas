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
  code888.protocol,
  code888.provider;

{ core finish → code888 finish（frNone→frUnknown 缺省收敛；其余按名）。 }
function CoreFinishToCode888Finish(
  const ACore: nextpas.core.agent.base.TFinishReason): TFinishReason;
{ core usage → code888 usage + HasUsage（HasUsage := Known；未知腿落 0，
  语义变化显式：core 零值仍 Known，code888 侧以 HasUsage 为准；
  Total := TotalKnownTokens 饱和和；NonCached 无对应恒 0）。 }
procedure CoreUsageToCode888Usage(
  const ACore: nextpas.core.agent.base.TTokenUsage;
  out AUsage: TTokenUsage; out AHasUsage: Boolean);
{ core 错误码 → code888 错误码（transport/timeout/server 合并为 transport；
  invalid/notfound/config/toolfail/budget/none 全落 other 有损收敛；
  aecNone 永不进本函数——调用方以 sdkError Kind 为前置）。 }
function CoreErrorToLLMCode(
  const ACore: nextpas.core.agent.base.TAgentErrorCode): TLLMErrorCode;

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
  AUsage.TotalTokens := ACore.TotalKnownTokens;
  AUsage.NonCachedInputTokens := 0;
  AUsage.CacheReadInputTokens := KnownOrZero(ACore.CacheReadInputTokens);
  AUsage.CacheWriteInputTokens := KnownOrZero(ACore.CacheWriteInputTokens);
  AUsage.ReasoningTokens := KnownOrZero(ACore.ReasoningTokens);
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

end.
