unit code888.provider.sampling;
{**
 * 采样策略面 + token 粗估独立单元（K3.3，G-sampler）。
 * 对标 xai-grok-sampler / xai-token-estimation 的分离形状，不引入 actor 模型。
 * 估算：EstimateMessageTokens 自 runtime.compact 逐字搬入（4 字符 1 token，
 * 文本/思考/工具调用输入/工具结果文本错/JSON 输出累字符；与计费 WeightedTokens/Deduct
 * 分名分域：估算=压缩规划启发，计费=turn 预算扣减）。
 * 策略：ISamplingPolicy（Name/Apply/Describe）+ 注册表；内置 'default' 哨兵
 * 直通（生产从未设置采样温度，一切走 TCompletionOptions 哨兵 + 适配器缺省，
 * 故数值 preset 无代码锚点，本刀拒绝臆造，注册表为扩展点）。
 * 纯函数/无 IO；禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.provider.types,
  code888.provider.retry;

{ 粗估 token（文本/思考/工具调用输入/工具结果文本错/JSON 输出，均按 4 字符 1 token） }
function EstimateMessageTokens(const AMsgs: array of TMessage): Int64;

type
  { 采样策略（宿主无关：只改 TCompletionOptions，不碰传输/预算） }
  ISamplingPolicy = interface
    ['{C3A38880-1D22-4E18-9B01-C0DE888F0033}']
    function Name: string;
    procedure Apply(var Options: TCompletionOptions);
    function Describe: string;
  end;

{ 策略注册（同名覆盖；'default' 内置，直通哨兵） }
procedure RegisterSamplingPolicy(const APolicy: ISamplingPolicy);
{ 策略构造（未注册名 → EInvalidArgument 点名已知表） }
function NewSamplingPolicy(const AName: string): ISamplingPolicy;
{ 已注册策略名（注册序） }
function SamplingPolicyNames: specialize TArray<string>;
{ 单签名复用：策略施加到 Options 拷贝后返回（const 零拷贝入参；结果记录值拷贝，
  无堆分配；未知名抛 EInvalidArgument 点名已知表，与 NewSamplingPolicy 同源） }
function SamplingEffectiveOptions(const APolicyName: string;
  const ABase: TCompletionOptions): TCompletionOptions;

{ ── K10 layered sampling contract ─────────────────────────────────────
  Pascal sync adaptation ruling: request_compression DEFER (sync path keeps
  full request, no incremental streaming compression), prewarm ADOPT (warm
  connection before first token). Retry top clamps max retries; jitter is
  deterministic 10pct integer math (no floats); doom state is per-attempt
  value isolation (record copy, no shared counter); server Retry-After is
  passed through with 10s cap. Pure, no IO. }
type
  TSamplingLayer = (slRequest, slCompression, slPrewarm);
  TAdaptRuling = (arAdopt, arDefer);

function SamplingLayerRuling(ALayer: TSamplingLayer): TAdaptRuling;
function SamplingRequestCompressionRuling: TAdaptRuling;
function SamplingPrewarmRuling: TAdaptRuling;
function AdaptRulingToStr(ARuling: TAdaptRuling): string;
function SamplingLayerToStr(ALayer: TSamplingLayer): string;
{ Retry top: negative clamps to 0. }
function SamplingRetryTop(AMaxRetries: Integer): Integer;
{ Deterministic jitter: base +/-10pct hashed by attempt (no floats).
  采样域独立抖动，退避 shaping 归 LLMBackoffCoreMs. }
function SamplingJitterMs(ABaseMs: Int64; AAttempt: Integer): Int64;
{ Doom per-attempt isolation: value copy (mutating result never touches base). }
function SamplingDoomIsolated(const ABase: TCompletionOptions;
  AAttempt: Integer): TCompletionOptions;
{ Server signal: thin forward LLMClampRetryHintMs, single source provider fast cap 10s, <0 passthrough. }
function SamplingServerSignal(ARetryAfterMs: Int64): Int64;

implementation

{ EInvalidArgument 经 nextpas.core.base（interface 段已引，无它依赖）。 }

function EstimateMessageTokens(const AMsgs: array of TMessage): Int64;
var
  I, J: Integer;
  Chars: Int64;
begin
  Chars := 0;
  for I := 0 to High(AMsgs) do
    for J := 0 to High(AMsgs[I].Parts) do
      case AMsgs[I].Parts[J].Kind of
        pkText, pkThinking:
          Inc(Chars, Length(AMsgs[I].Parts[J].Text));
        pkToolUse:
          Inc(Chars, Length(string(AMsgs[I].Parts[J].ToolUse.Input)));
        pkToolResult:
          { trbJson leg: Output counts same (Chars+3) div 4; pkImage intentionally uncounted }
          Inc(Chars, Length(AMsgs[I].Parts[J].ToolResult.Text) +
            Length(AMsgs[I].Parts[J].ToolResult.Error) +
            Length(string(AMsgs[I].Parts[J].ToolResult.Output)));
      end;
  Result := (Chars + 3) div 4;
end;

type
  TDefaultSamplingPolicy = class(TInterfacedObject, ISamplingPolicy)
  public
    function Name: string;
    procedure Apply(var Options: TCompletionOptions);
    function Describe: string;
  end;

function TDefaultSamplingPolicy.Name: string;
begin
  Result := 'default';
end;

procedure TDefaultSamplingPolicy.Apply(var Options: TCompletionOptions);
begin
  { 哨兵直通：不改任何域，适配器缺省生效 }
end;

function TDefaultSamplingPolicy.Describe: string;
begin
  Result := 'default: passthrough sentinel options (adapter defaults apply)';
end;

var
  GPolicies: array of ISamplingPolicy;

procedure EnsureDefaults;
begin
  if Length(GPolicies) = 0 then
  begin
    SetLength(GPolicies, 1);
    GPolicies[0] := TDefaultSamplingPolicy.Create;
  end;
end;

procedure RegisterSamplingPolicy(const APolicy: ISamplingPolicy);
var
  I: Integer;
begin
  if APolicy = nil then
    raise EInvalidArgument.Create('RegisterSamplingPolicy: nil policy rejected');
  if APolicy.Name = '' then
    raise EInvalidArgument.Create('RegisterSamplingPolicy: empty name rejected');
  EnsureDefaults;
  for I := 0 to High(GPolicies) do
    if GPolicies[I].Name = APolicy.Name then
    begin
      GPolicies[I] := APolicy;
      Exit;
    end;
  SetLength(GPolicies, Length(GPolicies) + 1);
  GPolicies[High(GPolicies)] := APolicy;
end;

function NewSamplingPolicy(const AName: string): ISamplingPolicy;
var
  I: Integer;
  Known: string;
begin
  EnsureDefaults;
  for I := 0 to High(GPolicies) do
    if GPolicies[I].Name = AName then
      Exit(GPolicies[I]);
  Known := '';
  for I := 0 to High(GPolicies) do
  begin
    if Known <> '' then
      Known := Known + ', ';
    Known := Known + GPolicies[I].Name;
  end;
  raise EInvalidArgument.Create('unknown sampling policy "' + AName +
    '" (known: ' + Known + ')');
end;

function SamplingPolicyNames: specialize TArray<string>;
var
  I: Integer;
begin
  EnsureDefaults;
  Result := nil;
  SetLength(Result, Length(GPolicies));
  for I := 0 to High(GPolicies) do
    Result[I] := GPolicies[I].Name;
end;

function SamplingEffectiveOptions(const APolicyName: string;
  const ABase: TCompletionOptions): TCompletionOptions;
var
  P: ISamplingPolicy;
begin
  P := NewSamplingPolicy(APolicyName);
  Result := ABase;
  P.Apply(Result);
end;

function SamplingLayerRuling(ALayer: TSamplingLayer): TAdaptRuling;
begin
  case ALayer of
    slPrewarm: Result := arAdopt;
  else
    Result := arDefer;
  end;
end;

function SamplingRequestCompressionRuling: TAdaptRuling;
begin
  Result := arDefer;
end;

function SamplingPrewarmRuling: TAdaptRuling;
begin
  Result := arAdopt;
end;

function AdaptRulingToStr(ARuling: TAdaptRuling): string;
begin
  if ARuling = arAdopt then
    Result := 'adopt'
  else
    Result := 'defer';
end;

function SamplingLayerToStr(ALayer: TSamplingLayer): string;
begin
  case ALayer of
    slRequest: Result := 'request';
    slCompression: Result := 'request_compression';
  else
    Result := 'prewarm';
  end;
end;

function SamplingRetryTop(AMaxRetries: Integer): Integer;
begin
  if AMaxRetries < 0 then
    Result := 0
  else
    Result := AMaxRetries;
end;

function SamplingJitterMs(ABaseMs: Int64; AAttempt: Integer): Int64;
var
  Delta, RangeSpan: Int64;
  U: QWord;
begin
  if ABaseMs <= 0 then
    Exit(ABaseMs);
  if AAttempt < 0 then
    AAttempt := 0;
  Delta := ABaseMs div 10;
  RangeSpan := Delta * 2 + 1;
  U := QWord(AAttempt) * QWord(2654435761) xor QWord(ABaseMs) *
    QWord(6364136223846793005);
  Result := ABaseMs - Delta + Int64(U mod QWord(RangeSpan));
  if Result < 0 then
    Result := 0;
end;

function SamplingDoomIsolated(const ABase: TCompletionOptions;
  AAttempt: Integer): TCompletionOptions;
begin
  if AAttempt < 0 then
    AAttempt := 0;
  Result := ABase;
end;

function SamplingServerSignal(ARetryAfterMs: Int64): Int64;
begin
  Result := LLMClampRetryHintMs(ARetryAfterMs);
end;

end.
