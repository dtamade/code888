unit code888.provider.usage;
{**
 * provider.usage — A05c 跨 provider usage 字段规范化（纯表 + 纯函数）。
 * 输入是各适配器已折叠的 TTokenUsage；输出仍同一 record，只把 provider
 * 不支持的缓存/推理字段清零，避免伪造缓存命中/推理 token。
 * 未知 provider 原样透传（不丢上游已解析字段）；未知 usage 由 HasUsage
 * 单独携带，本单元不把“不支持字段”误判为“整轮未知”。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.protocol.types;

type
  TUsageProvider = (upUnknown, upOpenAI, upAnthropic, upGemini, upGrok,
    upFake, upReplay);

  TUsageCapabilities = record
    CacheRead: Boolean;
    CacheWrite: Boolean;
    Reasoning: Boolean;
  end;

function UsageProviderOf(const AName: string): TUsageProvider;
function UsageCapabilitiesOf(AProvider: TUsageProvider): TUsageCapabilities;
{ provider 不支持的字段清零；total 缺失时补 input+output；CostNanos 保留。 }
function CanonicalUsage(AProvider: TUsageProvider; const U: TTokenUsage;
  AHasUsage: Boolean): TTokenUsage;

implementation

function UsageProviderOf(const AName: string): TUsageProvider;
var
  L: string;
begin
  L := LowerCase(Trim(AName));
  if (L = 'openai') or (L = 'openai_compat') or (L = 'openai_responses') then
    Result := upOpenAI
  else if (L = 'anthropic') or (L = 'claude') then
    Result := upAnthropic
  else if (L = 'gemini') or (L = 'google') then
    Result := upGemini
  else if (L = 'grok') or (L = 'xai') then
    Result := upGrok
  else if L = 'fake' then
    Result := upFake
  else if L = 'replay' then
    Result := upReplay
  else
    Result := upUnknown;
end;

function UsageCapabilitiesOf(AProvider: TUsageProvider): TUsageCapabilities;
begin
  Result := Default(TUsageCapabilities);
  case AProvider of
    upOpenAI:
      begin
        Result.CacheRead := True;
        Result.Reasoning := True;
      end;
    upAnthropic:
      begin
        Result.CacheRead := True;
        Result.CacheWrite := True;
      end;
    upGemini:
      begin
        Result.CacheRead := True;
        Result.Reasoning := True;
      end;
    upGrok:
      begin
        Result.CacheRead := True;
        Result.Reasoning := True;
      end;
    upFake, upReplay:
      { 固定 usage 只有 input/output；cache/reasoning 不支持。 }
      ;
    else
      begin
        { 未知 provider：不臆断支持面，保留适配器已给字段（上层解析负责）。 }
        Result.CacheRead := True;
        Result.CacheWrite := True;
        Result.Reasoning := True;
      end;
  end;
end;

function CanonicalUsage(AProvider: TUsageProvider; const U: TTokenUsage;
  AHasUsage: Boolean): TTokenUsage;
var
  C: TUsageCapabilities;
begin
  Result := U;
  if not AHasUsage then
    Exit;
  C := UsageCapabilitiesOf(AProvider);
  if not C.CacheRead then
    Result.CacheReadInputTokens := 0;
  if not C.CacheWrite then
    Result.CacheWriteInputTokens := 0;
  if not C.Reasoning then
    Result.ReasoningTokens := 0;
  if (Result.TotalTokens <= 0) then
    Result.TotalTokens := Result.InputTokens + Result.OutputTokens;
end;

end.
