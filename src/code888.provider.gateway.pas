{**
 * provider.gateway — opencodeGateway888 兼容网关错误分类纯面（R-series T-PR6）。
 *
 * mappings/opencode-gateway.md §6 四型映射的代码落点（此前文档超前、adapter
 * 零实现，grep FreeTier/轮换零命中实证）：
 * FreeTier(403 指纹门透传) → 轮换信号值对象 / RateLimit(429) → 等待 /
 * Auth(400/401) → 透传（401 走 B8）/ Transport(5xx) → 预算。
 * 纯函数零 IO；换出口 IP 执行 + 备用基址自动切换书面 defer（无出口管理面，
 * 备用复用 T-PR4b 名单链，见 mappings §7 注记）。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

unit code888.provider.gateway;

interface

uses
  code888.protocol.types; { TFinishReason：底层 types 单源，零 code888 依赖，无环 }

type
  TGatewayVerdict = (
    gvRotateEgress,   { 403 FreeTier 指纹门：换出口 IP 再试（有界，不冷却整 IP） }
    gvWaitRetry,      { 429 限流：同 IP 等待再试（Retry-After 由调用方 honor） }
    gvPassthrough,    { 400/401：透传不换 IP（401 走 B8 单次刷新） }
    gvToBudget        { 5xx/传输错：进重试预算 }
  );

  TGatewayClass = record
    Verdict: TGatewayVerdict;
    RetryAfterMs: Int64; { 429 hint 透传（<0 = 无）；其余 verdict 恒 -1 }
  end;

{ 四型 classify 纯函数（status + body + retryAfterMs Hint；无传输无 sleep） }
function ClassifyGatewayError(AStatus: Integer; const ABody: string;
  ARetryAfterMs: Int64): TGatewayClass;
{ 403 FreeTier 指纹判定（网关 classify.go FreeUsageLimitError 同构关键词） }
function GatewayIsFreeTier(AStatus: Integer; const ABody: string): Boolean;

const
  { Q-series Q-T1：轮换信号后缀单源（FreeTier 指纹体经映射为可重试
    lecTransport 时附带，原文透传不丢指纹；fallback 链按既有可重试语义
    自动切下一家，轮换执行沿 T-PR4b 名单链）。 }
  GatewayRotateHint = '[gateway:rotate-egress]';

{ Q-series Q-T1：verdict→是否可重试纯函数单源（FreeTier 轮换信号可重试；
  429 等待可重试；透传/预算沿既有映射，预算内可重试与否由调用方映射定，
  本函数只答“是否值得切下一家”：rotate/wait=True，其余 False）。 }
function GatewayVerdictToRetryable(AVerdict: TGatewayVerdict): Boolean;

{ P6 T-P8：Gemini finish/block 原因纯分类（core decode 单源镜像，不分裂：
  SAFETY 家族 SAFETY/PROHIBITED_CONTENT/BLOCKLIST/SPII（沿 core
  GeminiContentFilter）+ opencode 超集 RECITATION（core 无此键，此处显式
  加法收敛并注记，不回写 core）→ frContentFilter；STOP → frStop（tool-calls
  升级由解码点按 parts 有无判定，沿 core decode 298-299，本纯面不臆造）；
  MAX_TOKENS → frLength；MALFORMED_FUNCTION_CALL → frError；空/
  FINISH_REASON_UNSPECIFIED/未映射 → frUnknown（core frNone 经 coremapping
  收敛 frUnknown）。blockReason 非空非 BLOCK_REASON_UNSPECIFIED 一票
  contentFilter（沿 core promptFeedback 拦截）。确值比对（wire 大写枚举，
  大小写不归一）。context-overflow 不在此判定（LLMBodyIsContextOverflow
  单源，不立第二正则）。 }
function ClassifyGeminiError(const AFinishReason, ABlockReason: string): TFinishReason;
{ P6 T-P8：Grok should_retry 否决纯面（AShouldRetryHint 沿 core
  AgentShouldRetryHeader：1=true / 0=false / -1=缺席；0 即一票否决返 False，
  状态纵可重试亦不重试；其余沿 AStatusRetryable——调用方传入
  LLMStatusIsRetryable 结果，状态表不分裂。429 独立阈值语义注记：
  Grok 429 仍走通用 429 腿，无独立阈值，阈值诉求待网关遥测立项后评估。） }
function ClassifyGrokError(AStatusRetryable: Boolean; AShouldRetryHint: Integer): Boolean;

{ GW-T6 本地遥测 + 最小熔断（内存纯计数，无 IO/无 OTel/无外发；调用方串行
  上下文沿现有链，无锁 O(1)；熔断默认关闭 fail-open，形状 frozen）。 }
type
  TGatewayStats = record
    Rotate: Int64;
    Wait: Int64;
    Budget: Int64;
    Passthrough: Int64;
    Switches: Int64;
    Waits: Int64;
    Hedges: Int64;
    EstimateErrSum: Int64;
    EstimateErrN: Int64;
  end;

function EmptyGatewayStats: TGatewayStats;
procedure GatewayStatsRecord(var AStats: TGatewayStats; AVerdict: TGatewayVerdict);
procedure GatewayStatsReset(var AStats: TGatewayStats);
function GatewayStatsSnapshot(const AStats: TGatewayStats): TGatewayStats;
{ 最小连续失败熔断谓词（阈值默认关闭 fail-open：AThreshold<=0 恒 False；
  半开单探针形状 frozen，默认不启用；纯函数）。 }
function GatewayBreakerShouldOpen(AConsecutiveFailures, AThreshold: Integer): Boolean;
function GatewayBreakerThreshold: Integer;

implementation

function GatewayIsFreeTier(AStatus: Integer; const ABody: string): Boolean;
var
  L: string;
begin
  if AStatus <> 403 then
    Exit(False);
  L := LowerCase(ABody);
  Result := (Pos('freetier', L) > 0) or (Pos('free_tier', L) > 0) or
    (Pos('freeusage', L) > 0) or (Pos('free_usage', L) > 0) or
    (Pos('freecamo', L) > 0);
end;

function ClassifyGatewayError(AStatus: Integer; const ABody: string;
  ARetryAfterMs: Int64): TGatewayClass;
begin
  Result.RetryAfterMs := -1;
  if GatewayIsFreeTier(AStatus, ABody) then
  begin
    Result.Verdict := gvRotateEgress;
    Exit;
  end;
  if AStatus = 429 then
  begin
    Result.Verdict := gvWaitRetry;
    Result.RetryAfterMs := ARetryAfterMs;
    Exit;
  end;
  if (AStatus = 400) or (AStatus = 401) then
  begin
    Result.Verdict := gvPassthrough;
    Exit;
  end;
  Result.Verdict := gvToBudget;
end;

function GatewayVerdictToRetryable(AVerdict: TGatewayVerdict): Boolean;
begin
  case AVerdict of
    gvRotateEgress, gvWaitRetry:
      Result := True;
  else
    Result := False;
  end;
end;

function ClassifyGeminiError(const AFinishReason, ABlockReason: string): TFinishReason;
begin
  if (ABlockReason <> '') and (ABlockReason <> 'BLOCK_REASON_UNSPECIFIED') then
    Exit(frContentFilter);
  if AFinishReason = 'STOP' then
    Exit(frStop);
  if AFinishReason = 'MAX_TOKENS' then
    Exit(frLength);
  if (AFinishReason = 'SAFETY') or (AFinishReason = 'PROHIBITED_CONTENT') or
    (AFinishReason = 'BLOCKLIST') or (AFinishReason = 'SPII') or
    (AFinishReason = 'RECITATION') then
    Exit(frContentFilter);
  if AFinishReason = 'MALFORMED_FUNCTION_CALL' then
    Exit(frError);
  Result := frUnknown;
end;

function ClassifyGrokError(AStatusRetryable: Boolean; AShouldRetryHint: Integer): Boolean;
begin
  if AShouldRetryHint = 0 then
    Exit(False);
  Result := AStatusRetryable;
end;

function EmptyGatewayStats: TGatewayStats;
begin
  Result.Rotate := 0;
  Result.Wait := 0;
  Result.Budget := 0;
  Result.Passthrough := 0;
  Result.Switches := 0;
  Result.Waits := 0;
  Result.Hedges := 0;
  Result.EstimateErrSum := 0;
  Result.EstimateErrN := 0;
end;

procedure GatewayStatsRecord(var AStats: TGatewayStats; AVerdict: TGatewayVerdict);
begin
  case AVerdict of
    gvRotateEgress: Inc(AStats.Rotate);
    gvWaitRetry: Inc(AStats.Wait);
    gvToBudget: Inc(AStats.Budget);
    gvPassthrough: Inc(AStats.Passthrough);
  end;
end;

procedure GatewayStatsReset(var AStats: TGatewayStats);
begin
  AStats := EmptyGatewayStats;
end;

function GatewayStatsSnapshot(const AStats: TGatewayStats): TGatewayStats;
begin
  Result := AStats;
end;

const
  kGatewayBreakerDefaultThreshold = 0; { 默认关闭 fail-open：<=0 恒 False }

function GatewayBreakerThreshold: Integer;
begin
  Result := kGatewayBreakerDefaultThreshold;
end;

function GatewayBreakerShouldOpen(AConsecutiveFailures, AThreshold: Integer): Boolean;
begin
  { 默认关闭：阈值<=0 恒 False（fail-open）；启用后连续失败达阈值即开；
    半开单探针由调用方执行（本谓词只答开/闭），形状 frozen。 }
  if AThreshold <= 0 then
    Exit(False);
  if AConsecutiveFailures < 0 then
    AConsecutiveFailures := 0;
  Result := AConsecutiveFailures >= AThreshold;
end;

end.
