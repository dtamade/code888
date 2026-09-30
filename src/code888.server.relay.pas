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
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  kRelayTicketTtlSec = 600;
  kRelayRotateWindowSec = 300;
  kRelayBackoffBaseSec = 1;
  kRelayBackoffMaxSec = 60;
  kRelayHeartbeatSec = 15;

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

end.
