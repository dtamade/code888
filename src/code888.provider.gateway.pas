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

end.
