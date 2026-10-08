unit code888.server.relay.audit;

{**
 * server/relay.audit — 出站审计事件（L5 §5a/§6，server 单模块）。
 *
 * 下层纯形：事件形状 + 有界环形 + 计数 + 渲染（无锁、无 IO）。
 * 上层共享日志：mutex 守护环形，link 与 agent 双生产者（link 记
 * connect/disconnect/reconnect，agent 记 dedup/route）。
 * hub DB（签发/撤销/接入/路由四类、保留 90d）归 codehub888 外部存储；
 * 本日志为同形前置（kind/transport/tenant/ms/detail），门测断言
 * 生命周期（connect→disconnect→reconnect 可查）。
 *
 * 容量：256 条环形（满时丢最旧，DroppedOldest 可查，不静默）。
 * 预算（冻结 H-T8；复杂度界 M14-L5-⑤ T-Fcost 同形）：单次追加 O(256) 前移上限，
 * 自锁短临界；256 条有界故测量优先不改结构（gated5 耗时日志为证）；
 * `DroppedOldest` 与 stats `DroppedKeys` 配对可查为 DB 前置交接点。
 * 扫描面（N-T6 点名）：`RelayAuditCountByKind/RelayAuditHasKind` 锁内线性
 * 扫描上限 n≤256，短临界；n 有界故不建索引。
 * 自锁：共享日志操作自带锁；纯环形函数保持无锁。
 * 单例语义（冻结，L-TC）：进程单共享日志；AuditMu 为内层锁（外层 LinkMu，
 * 单向不交叉，见 relay.link 头注）；并行套件串行复位。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync;

const
  kRelayAuditCap = 256;
  { Detail 长度帽（ch；超限截断加标记，环有界且载荷有界）。 }
  kRelayAuditDetailMax = 256;

type
  TRelayAuditKind = (
    rakConnect,
    rakDisconnect,
    rakReconnect,
    rakRoute,
    rakDedup,
    rakShed
  );

  TRelayAuditEvent = record
    Seq: Int64;
    Ms: QWord;
    Kind: TRelayAuditKind;
    Transport: string;
    Tenant: string;
    Detail: string;
  end;

  TRelayAuditLog = record
    Events: array of TRelayAuditEvent;
    NextSeq: Int64;
    DroppedOldest: Int64;
  end;

{ 追加一条（纯环形操作，无锁；Seq 自增；满时丢最旧一条并记数）。 }
procedure RelayAuditAppend(var L: TRelayAuditLog; AKind: TRelayAuditKind;
  const ATransport, ATenant, ADetail: string; AMs: QWord);
{ Detail 截断纯算（256ch 内原样；超限截断加标记）。 }
function RelayAuditClipDetail(const ADetail: string): string;
{ 按 kind 计数（审计四类可查）。 }
function RelayAuditCountByKind(const L: TRelayAuditLog;
  AKind: TRelayAuditKind): Int64;
function RelayAuditCount(const L: TRelayAuditLog): Integer;
{ 单条渲染（`seq kind transport tenant detail`，无换行，Detail 原样）。 }
function RelayAuditFormat(const E: TRelayAuditEvent): string;
function RelayAuditKindName(AKind: TRelayAuditKind): string;
{ hub 四类归类（`access` / `route`；`issue` / `revoke` 为 hub 侧签发面，
  无环来源，归类表见 codeServer888 §13.3；本函数只定环侧两类）。 }
function RelayAuditHubCategory(AKind: TRelayAuditKind): string;
{ 补齐间隔纯算（L5-④ F-T4：后来 Ms ≥ 先前 Ms 即差值，否则 0；
  时钟回拨永 0，与 PingDue/Liveness 回拨永假同源）。 }
function RelayAuditGapMs(APrevMs, ALaterMs: QWord): Int64;

{ 进程共享日志（自锁；link/agent 双生产者，共一环）。 }
procedure RelayAuditEmit(AKind: TRelayAuditKind;
  const ATransport, ATenant, ADetail: string; AMs: QWord);
function RelayAuditSharedCountByKind(AKind: TRelayAuditKind): Int64;
function RelayAuditSharedCount: Integer;
function RelayAuditHasKind(AKind: TRelayAuditKind;
  const ATransport, ATenant: string): Boolean;
procedure RelayAuditReset;
{ M14-L5-⑤ T-B：溢出丢最旧计数共享读（自锁；进程累计；复位归零）。 }
function RelayAuditDroppedOldest: Int64;

implementation

var
  GAuditMu: INativeMutex;
  GAuditLog: TRelayAuditLog;

function AuditMu: INativeMutex;
begin
  if GAuditMu = nil then
    GAuditMu := Mutex;
  Result := GAuditMu;
end;

function RelayAuditKindName(AKind: TRelayAuditKind): string;
begin
  Result := 'unknown';
  case AKind of
    rakConnect: Result := 'connect';
    rakDisconnect: Result := 'disconnect';
    rakReconnect: Result := 'reconnect';
    rakRoute: Result := 'route';
    rakDedup: Result := 'dedup';
    rakShed: Result := 'shed';
  end;
end;

function RelayAuditClipDetail(const ADetail: string): string;
begin
  if Length(ADetail) <= kRelayAuditDetailMax then
    Exit(ADetail);
  Result := System.Copy(ADetail, 1, kRelayAuditDetailMax) + '...[truncated]';
end;

procedure RelayAuditAppend(var L: TRelayAuditLog; AKind: TRelayAuditKind;
  const ATransport, ATenant, ADetail: string; AMs: QWord);
var
  E: TRelayAuditEvent;
  I: Integer;
begin
  E.Seq := L.NextSeq;
  Inc(L.NextSeq);
  E.Ms := AMs;
  E.Kind := AKind;
  E.Transport := ATransport;
  E.Tenant := ATenant;
  E.Detail := RelayAuditClipDetail(ADetail);
  if Length(L.Events) >= kRelayAuditCap then
  begin
    for I := 1 to High(L.Events) do
      L.Events[I - 1] := L.Events[I];
    SetLength(L.Events, kRelayAuditCap - 1);
    Inc(L.DroppedOldest);
  end;
  SetLength(L.Events, Length(L.Events) + 1);
  L.Events[High(L.Events)] := E;
end;

function RelayAuditCountByKind(const L: TRelayAuditLog;
  AKind: TRelayAuditKind): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(L.Events) do
    if L.Events[I].Kind = AKind then
      Inc(Result);
end;

function RelayAuditCount(const L: TRelayAuditLog): Integer;
begin
  Result := Length(L.Events);
end;

function RelayAuditFormat(const E: TRelayAuditEvent): string;
begin
  Result := IntToStr(E.Seq) + ' ' + RelayAuditKindName(E.Kind) + ' ' +
    E.Transport + ' ' + E.Tenant + ' ' + E.Detail;
end;

function RelayAuditHubCategory(AKind: TRelayAuditKind): string;
begin
  case AKind of
    rakConnect, rakDisconnect: Result := 'access';
    rakReconnect, rakRoute, rakDedup, rakShed: Result := 'route';
  else
    Result := 'route';
  end;
end;

function RelayAuditGapMs(APrevMs, ALaterMs: QWord): Int64;
begin
  if ALaterMs < APrevMs then
    Exit(0);
  Result := Int64(ALaterMs - APrevMs);
end;

procedure RelayAuditEmit(AKind: TRelayAuditKind;
  const ATransport, ATenant, ADetail: string; AMs: QWord);
begin
  AuditMu.Acquire;
  try
    RelayAuditAppend(GAuditLog, AKind, ATransport, ATenant, ADetail, AMs);
  finally
    AuditMu.Release;
  end;
end;

function RelayAuditSharedCountByKind(AKind: TRelayAuditKind): Int64;
begin
  AuditMu.Acquire;
  try
    Result := RelayAuditCountByKind(GAuditLog, AKind);
  finally
    AuditMu.Release;
  end;
end;

function RelayAuditSharedCount: Integer;
begin
  AuditMu.Acquire;
  try
    Result := RelayAuditCount(GAuditLog);
  finally
    AuditMu.Release;
  end;
end;

function RelayAuditHasKind(AKind: TRelayAuditKind;
  const ATransport, ATenant: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  AuditMu.Acquire;
  try
    for I := 0 to High(GAuditLog.Events) do
      if (GAuditLog.Events[I].Kind = AKind) and
         (GAuditLog.Events[I].Transport = ATransport) and
         (GAuditLog.Events[I].Tenant = ATenant) then
        Exit(True);
  finally
    AuditMu.Release;
  end;
end;

procedure RelayAuditReset;
begin
  AuditMu.Acquire;
  try
    SetLength(GAuditLog.Events, 0);
    GAuditLog.NextSeq := 0;
    GAuditLog.DroppedOldest := 0;
  finally
    AuditMu.Release;
  end;
end;

function RelayAuditDroppedOldest: Int64;
begin
  AuditMu.Acquire;
  try
    Result := GAuditLog.DroppedOldest;
  finally
    AuditMu.Release;
  end;
end;

end.
