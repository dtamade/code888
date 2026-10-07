unit code888.server.relay;

{**
 * server/relay — 出站 WSS 常驻纯面（R3 L2，server 单模块）。
 *
 * 薄编排：本单元只做纯决策（票据窗、退避、心跳续命），不建 socket、不跑
 * 线程、不直链 `http.impl.*`；传输只经 core 新门面（worktree 反哺后接入，
 * 本刀之前调用方按“门面缺席即不可用”处理）。
 *
 * 冻结值（与 hub CONTRACT §2-§4、R3 spec §2-§3 同源）：
 * 票据 TTL 600s、轮换双窗口 300s、退避 1s 起指数到 60s（+jitter）、
 * 心跳 15s（空闲驱逐窗内有心跳即续命）。
 *
 * L5 本地最佳形态（R-series）：
 * 存活判定走 RelayLivenessExpired（deadline = min(4×heartbeat,120s)，
 * 仅 RTT 证明重装，无进展不续命，时钟回拨永假）；
 * 完整重连等待走 RelayReconnectDelayMs（backoff + 散射 + 服务端 hint 取严，
 * 60s cap，300s 钳制上界）；
 * 过载帧 data 走 RelayShedData 单源（本地 D37 与未来 tenant-relay 共用）；
 * 出站拨号头走 RelayDialBearerValue/RelayDialTenantValue 单源；
 * 转发可重放分类走 RelayFrameReplayable（查询/订阅可重放，执行不可重放）。
 * 转发准入走 RelayForwardDecision（三输入全真才转：租户允许 + 方法可重放 +
 * 载荷 64KiB 内；hub 只转分界可测形态，产品 link 本刀仍只保活，见 §13.4）。
 * RelayHeartbeatKeepsAlive 保留旧语义（兼容旧门测；新代码以 RelayLivenessExpired 为准）。
 * Liveness 产品接线（RTT 跟踪 + 到期驱逐）待 core Pong 读面确认后另刀，本刀纯面先行。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv;

const
  kRelayTicketTtlSec = 600;
  kRelayRotateWindowSec = 300;
  kRelayBackoffBaseSec = 1;
  kRelayBackoffMaxSec = 60;
  kRelayHeartbeatSec = 15;
  { 存活 deadline 上界（s；grok min(4×ping,120s) 同形，hub ~150s 空闲之下）。 }
  kRelayLivenessCapSec = 120;
  { 心跳钳制窗（s；与 config hub.heartbeat_s 1..120 同源，越界走缺省）。 }
  kRelayHeartbeatMinSec = 1;
  kRelayHeartbeatMaxSec = 120;
  { 重连等待上界（ms；60s cap 之上的钳制网，hint 失控不穿透）。 }
  kRelayReconnectMaxMs = 300000;
  { 散射窗（ms；link 侧 kRelayLinkMaxJitterMs 保持同值，门测断言两者相等）。 }
  kRelayJitterWindowMs = 500;
  { 过载源键单源（-32002 data.source 取值；本地 D37 与未来 tenant-relay
    共用 RelayShedData 构造，逐字节稳定）。 }
  kRelayShedSourceLocal = 'local-d37';
  kRelayShedSourceTenant = 'tenant-relay';
  { 转发载荷上限（bytes；与 session 64KiB 截断同源；超限桩侧 REFUSED，
    调用方截断保证，环内不二次校验）。 }
  kRelayForwardPayloadMaxBytes = 65536;

type
  { 票据校验结果（纯判定；存储/撤销表归 hub DB，见 L3b-hub） }
  TRelayTicketVerdict = (rtvOk, rtvExpired, rtvRevoked, rtvWindow);

{ 票据窗判定（now/issuedAt 同单位秒；revoked 由调用方查撤销表传入） }
function RelayTicketCheck(ANowSec, AIssuedAtSec: Int64; ARevoked: Boolean): TRelayTicketVerdict; inline;
{ 轮换窗判定（old 仍在 300s 窗内即放行不断链） }
function RelayRotateAccepts(ANowSec, ARotatedAtSec: Int64): Boolean; inline;
{ 退避秒数（attempt 从 0 起：1s 指数到 60s 封顶；jitter 由调用方加） }
function RelayBackoffSec(AAttempt: Integer): Integer; inline;
{ 心跳续命（空闲驱逐窗内有心跳即续命） }
function RelayHeartbeatKeepsAlive(AIdleSec, AHeartbeatSec: Int64): Boolean; inline;
{ 确定性散射（0..499ms；同 attempt 同值，跨 attempt 散开，无 RNG；
  窗常量归本单元 kRelayJitterWindowMs，link 侧转调本函数）。 }
function RelayJitterMs(AAttempt: Integer): Integer; inline;
{ 存活到期（纯判定；仅 RTT 证明重装：ALastRttMs 为最近一次成功 Pong 时刻；
  无进展不续命；时钟回拨永假；heartbeat 越界走缺省 15s）。 }
function RelayLivenessExpired(ALastRttMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean; inline;
{ 完整重连等待（ms；backoff + 散射 + 服务端 hint 取严 + 60s cap +
  300s 防御性钳制（现 backoff 上界下不可达，防未来上界调整穿透）；
  AServerHintMs < 0 即无 hint）。 }
function RelayReconnectDelayMs(AAttempt: Integer;
  AServerHintMs: Int64): Int64; inline;
{ 过载帧 data 单源（-32002 turn_shed 配载；本地 D37 传 'local-d37'，
  未来 tenant-relay 传 'tenant-relay'；逐字节稳定，门测快照钉住）。 }
function RelayShedData(const ASource: string): string; inline;
{ M14-L5-⑤ T-C：过载细节帧 data additive 构造（RelayShedData 原形逐字节不动；
  本函数供将来 hub 富细节：缺席值 -1 即省略键，空 tenant 即省略；
  全字段键顺序稳定（code/retryable/source/tenant/limit/remaining/retryAfterMs），
  门测快照钉住。rate shed（retryable:true）为本仓唯一发射形；
  quota 形（retryable:false）归 hub 侧，见 CONTRACT shed 行分类，本仓不发射）。 }
function RelayShedDetailsData(const ASource, ATenant: string;
  ALimit, ARemaining: Int64; ARetryAfterMs: Int64): string;
{ 出站拨号头值单源（空票/空租户即 ''，调用方空值不组头）。 }
function RelayDialBearerValue(const ATicket: string): string; inline;
function RelayDialTenantValue(const ATenant: string): string; inline;
{ 转发可重放分类（查询/订阅帧可重放；执行副作用帧不可重放；
  未知方法不可重放 fail-closed）。 }
function RelayFrameReplayable(const AMethod: string): Boolean; inline;
{ 转发准入决策（纯判定；hub 只转分界：三输入全真才转，不建 socket、
  不跑 turn、不存真相；产品 link 本刀只保活，调用方以后继转发刀为准）。 }
function RelayForwardDecision(ATenantAllowed, AReplayable: Boolean;
  APayloadBytes: Int64): Boolean; inline;

implementation

function RelayTicketCheck(ANowSec, AIssuedAtSec: Int64; ARevoked: Boolean): TRelayTicketVerdict; inline;
begin
  if ARevoked then
    Exit(rtvRevoked);
  if ANowSec - AIssuedAtSec > kRelayTicketTtlSec then
    Exit(rtvExpired);
  Result := rtvOk;
end;

function RelayRotateAccepts(ANowSec, ARotatedAtSec: Int64): Boolean; inline;
begin
  Result := ANowSec - ARotatedAtSec <= kRelayRotateWindowSec;
end;

function RelayBackoffSec(AAttempt: Integer): Integer; inline;
var
  V: Integer;
begin
  if AAttempt < 0 then
    AAttempt := 0;
  if AAttempt > 6 then
    AAttempt := 6;
  V := kRelayBackoffBaseSec shl AAttempt;
  if V > kRelayBackoffMaxSec then
    V := kRelayBackoffMaxSec;
  Result := V;
end;

function RelayHeartbeatKeepsAlive(AIdleSec, AHeartbeatSec: Int64): Boolean; inline;
begin
  Result := AHeartbeatSec >= 0;
end;

function RelayJitterMs(AAttempt: Integer): Integer; inline;
begin
  if AAttempt < 0 then
    AAttempt := 0;
  Result := Integer((Int64(AAttempt) * 2654435761 + 12345) mod
    Int64(kRelayJitterWindowMs));
end;

function RelayLivenessExpired(ALastRttMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean; inline;
var
  LBeat, LDeadlineMs: QWord;
begin
  if (AHeartbeatSec < kRelayHeartbeatMinSec) or
    (AHeartbeatSec > kRelayHeartbeatMaxSec) then
    AHeartbeatSec := kRelayHeartbeatSec;
  if ANowMs < ALastRttMs then
    Exit(False);
  LBeat := QWord(AHeartbeatSec);
  if LBeat > QWord(kRelayLivenessCapSec) div 4 then
    LDeadlineMs := QWord(kRelayLivenessCapSec) * 1000
  else
    LDeadlineMs := LBeat * 4 * 1000;
  Result := (ANowMs - ALastRttMs) >= LDeadlineMs;
end;

function RelayReconnectDelayMs(AAttempt: Integer;
  AServerHintMs: Int64): Int64; inline;
var
  LTotal: Int64;
begin
  LTotal := Int64(RelayBackoffSec(AAttempt)) * 1000 +
    Int64(RelayJitterMs(AAttempt));
  if (AServerHintMs >= 0) and (AServerHintMs < LTotal) then
    LTotal := AServerHintMs;
  if LTotal > kRelayReconnectMaxMs then
    LTotal := kRelayReconnectMaxMs;
  Result := LTotal;
end;

function RelayShedData(const ASource: string): string; inline;
begin
  Result := '{"code":"turn_shed","retryable":true,"source":"' +
    Trim(ASource) + '"}';
end;

function RelayShedDetailsData(const ASource, ATenant: string;
  ALimit, ARemaining: Int64; ARetryAfterMs: Int64): string;
begin
  Result := '{"code":"turn_shed","retryable":true,"source":"' +
    Trim(ASource) + '"';
  if Trim(ATenant) <> '' then
    Result := Result + ',"tenant":"' + Trim(ATenant) + '"';
  if ALimit >= 0 then
    Result := Result + ',"limit":' + IntToStr(ALimit);
  if ARemaining >= 0 then
    Result := Result + ',"remaining":' + IntToStr(ARemaining);
  if ARetryAfterMs >= 0 then
    Result := Result + ',"retryAfterMs":' + IntToStr(ARetryAfterMs);
  Result := Result + '}';
end;

function RelayDialBearerValue(const ATicket: string): string; inline;
begin
  if Trim(ATicket) = '' then
    Exit('');
  Result := 'Bearer ' + Trim(ATicket);
end;

function RelayDialTenantValue(const ATenant: string): string; inline;
begin
  Result := Trim(ATenant);
end;

function RelayFrameReplayable(const AMethod: string): Boolean; inline;
begin
  Result := (AMethod = 'code888/state/get') or
    (AMethod = 'code888/event/subscribe') or
    (AMethod = 'code888/event/unsubscribe') or
    (AMethod = 'code888/control/ping') or
    (AMethod = 'code888/control/status');
end;

function RelayForwardDecision(ATenantAllowed, AReplayable: Boolean;
  APayloadBytes: Int64): Boolean; inline;
begin
  Result := ATenantAllowed and AReplayable and (APayloadBytes >= 0) and
    (APayloadBytes <= kRelayForwardPayloadMaxBytes);
end;

end.
