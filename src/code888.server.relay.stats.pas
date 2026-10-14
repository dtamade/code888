unit code888.server.relay.stats;

{**
 * server/relay.stats — 出站租户/传输分列统计（L5 §5a，server 单模块）。
 *
 * 下层纯面：单记录累加与均值（无锁、无 IO，门测单线程直驱）。
 * 上层注册表：键 = (transport effective, tenant)，mutex 守护，link 与
 * agent 双生产者（link 记握手/重连，agent 记本地 isReplay 去重）。
 * transport 取 HubTransportEffective 单源落定值（wss/tcp/quic）；本地引擎
 * 去重记 transport='local'（非出站，hub 侧去重由 hub 记，本表只收形状）。
 * 租户回退语义（冻结）：tenant='' 为本地聚合键（引擎本地路径无租户供给，
 * agent 去重即记此键）；hub 路径 tenant 由 link 配置透传，键形态不变，
 * 缺席读零不建桶。
 * 计数为进程累计（均值随运行稀释，窗口均值列后继）；`RelayStatsReset`
 * 为测试与运维复位点。
 * 窗口纪律（M14-L5-⑤ T-Fwin 冻结）：本表只做进程累计，不做滑动窗口/衰减；
 * 近期性需求方以 `RelayStatsReset` 复位后重采为准，窗口均值列后继。
 * hub DB（90d、sqlite）归 codehub888 外部存储，本表为同形计数前置。
 *
 * 容量：键上限 64（租户少，超限新键忽略并记 DroppedKeys，不静默）。
 * 预算（冻结 H-T8；复杂度界 T-Fcost 同形）：单次记数 O(64) 线性扫描上限，
 * 自锁短临界；64 键有界故测量优先不分片（gated5 耗时日志为证）；
 * 累计均值稀释由调用方经 `RelayStatsReset` 复位，窗口均值列后继。
 * 自锁：注册表操作自带锁，调用方无需外锁；纯函数保持无锁。
 * 读模型（M14-L5-⑤ G-G12）：Snapshot/DroppedKeys/KeyCount/UnknownDrops
 * 读亦取同一互斥（audit 侧 HasKind/CountByKind 同理，见 relay.audit）；
 * 高频方以一次 Snapshot 取齐 + Reset 后重采为准，不建索引/读写锁
 * （沿 T-Fcost 冻结）。
 * 单例语义（冻结，L-TC）：进程单注册表；StatsMu 为内层锁（外层 LinkMu，
 * 单向不交叉，见 relay.link 头注）；并行套件串行复位。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.text.conv;

const
  kRelayStatsMaxKeys = 64;
  { 本地引擎去重 transport 键（非出站；与 wss/tcp/quic 出站键正交）。 }
  kRelayStatsLocalTransport = 'local';

type
  { 单键累计（Handshakes>0 时 AvgHandshakeMs 有效）。 }
  TRelayTenantStats = record
    Handshakes: Int64;
    HandshakeMsTotal: Int64;
    Reconnects: Int64;
    IsReplayDeduped: Int64;
    ShedDropped: Int64;
  end;

  TRelayStatsEntry = record
    Transport: string;
    Tenant: string;
    Stats: TRelayTenantStats;
  end;

  TRelayStatsTable = record
    Items: array of TRelayStatsEntry;
    DroppedKeys: Int64;
  end;

{ 单记录累加（纯函数，返回新值；调用方写回表）。 }
function RelayStatsAddHandshake(const S: TRelayTenantStats;
  AElapsedMs: Int64): TRelayTenantStats;
function RelayStatsAddReconnect(const S: TRelayTenantStats): TRelayTenantStats;
function RelayStatsAddIsReplay(const S: TRelayTenantStats): TRelayTenantStats;
function RelayStatsAddShed(const S: TRelayTenantStats): TRelayTenantStats;
{ 握手均时（ms；零握手即 0，不除零）。 }
function RelayStatsAvgHandshakeMs(const S: TRelayTenantStats): Int64;

{ 表级累加（纯表操作，无锁；键不存在即建；满时 DroppedKeys++ 并忽略新键，
  既有键照常累加）。 }
procedure RelayStatsTableAddHandshake(var T: TRelayStatsTable;
  const ATransport, ATenant: string; AElapsedMs: Int64);
procedure RelayStatsTableAddReconnect(var T: TRelayStatsTable;
  const ATransport, ATenant: string);
procedure RelayStatsTableAddIsReplay(var T: TRelayStatsTable;
  const ATransport, ATenant: string);
procedure RelayStatsTableAddShed(var T: TRelayStatsTable;
  const ATransport, ATenant: string);
{ 快照读（缺席即零值，不建键）。 }
function RelayStatsTableGet(const T: TRelayStatsTable;
  const ATransport, ATenant: string): TRelayTenantStats;
function RelayStatsTableKeyCount(const T: TRelayStatsTable): Integer;
{ M14-L5-⑤ A-F2：租户归一单源（Trim；空仍 '' 本地聚合键；与 LinkStatTenant
  /SetStatTenant 同源；下游纯构造内联 Trim 为幂等防御，不另立单源）。 }
function RelayNormalizeTenant(const ATenant: string): string;

{ 进程共享注册表（自锁；link/agent 双生产者，共一表）。 }
procedure RelayStatsRecordHandshake(const ATransport, ATenant: string;
  AElapsedMs: Int64);
procedure RelayStatsRecordReconnect(const ATransport, ATenant: string);
procedure RelayStatsRecordIsReplay(const ATransport, ATenant: string);
procedure RelayStatsRecordShed(const ATransport, ATenant: string);
function RelayStatsSnapshot(const ATransport,
  ATenant: string): TRelayTenantStats;
procedure RelayStatsReset;
{ M14-L5-⑤ T-B：溢出丢键计数共享读（自锁；进程累计；复位归零）。 }
function RelayStatsDroppedKeys: Int64;
{ M14-L5-⑤ T-B 补刀：共享表键数读（自锁；未知串无键增长断言用）。 }
function RelayStatsKeyCount: Integer;
{ M14-L5-⑤ T-Funk：未知 transport 拒绝计数（自锁；`RelayLinkRecordLocalShed`
  未知串 no-op 前记一笔，不建空桶；复位归零）。 }
procedure RelayStatsRecordUnknownTransport;
function RelayStatsUnknownTransportDrops: Int64;

implementation

var
  GStatsMu: INativeMutex;
  GStatsTable: TRelayStatsTable;
  { M14-L5-⑤ T-Funk：未知 transport 拒绝计数（StatsMu 守护；与表键正交）。
    非 daemon.pas turn 埋点锁（同名不同实例，见 daemon.pas GStatsMu 段互指注记）。 }
  GUnknownTransportDrops: Int64 = 0;

function StatsMu: INativeMutex;
begin
  if GStatsMu = nil then
    GStatsMu := Mutex;
  Result := GStatsMu;
end;

function RelayStatsAddHandshake(const S: TRelayTenantStats;
  AElapsedMs: Int64): TRelayTenantStats;
begin
  Result := S;
  if AElapsedMs < 0 then
    AElapsedMs := 0;
  Inc(Result.Handshakes);
  Result.HandshakeMsTotal := Result.HandshakeMsTotal + AElapsedMs;
end;

function RelayStatsAddReconnect(const S: TRelayTenantStats): TRelayTenantStats;
begin
  Result := S;
  Inc(Result.Reconnects);
end;

function RelayStatsAddIsReplay(const S: TRelayTenantStats): TRelayTenantStats;
begin
  Result := S;
  Inc(Result.IsReplayDeduped);
end;

function RelayStatsAddShed(const S: TRelayTenantStats): TRelayTenantStats;
begin
  Result := S;
  Inc(Result.ShedDropped);
end;

function RelayStatsAvgHandshakeMs(const S: TRelayTenantStats): Int64;
begin
  if S.Handshakes <= 0 then
    Exit(0);
  Result := S.HandshakeMsTotal div S.Handshakes;
end;

function StatsFind(const T: TRelayStatsTable;
  const ATransport, ATenant: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(T.Items) do
    if (T.Items[I].Transport = ATransport) and
       (T.Items[I].Tenant = ATenant) then
      Exit(I);
  Result := -1;
end;

function StatsEnsure(var T: TRelayStatsTable;
  const ATransport, ATenant: string): Integer;
begin
  Result := StatsFind(T, ATransport, ATenant);
  if Result >= 0 then
    Exit;
  if Length(T.Items) >= kRelayStatsMaxKeys then
  begin
    Inc(T.DroppedKeys);
    Exit(-1);
  end;
  Result := Length(T.Items);
  SetLength(T.Items, Result + 1);
  T.Items[Result].Transport := ATransport;
  T.Items[Result].Tenant := ATenant;
  T.Items[Result].Stats.Handshakes := 0;
  T.Items[Result].Stats.HandshakeMsTotal := 0;
  T.Items[Result].Stats.Reconnects := 0;
  T.Items[Result].Stats.IsReplayDeduped := 0;
  T.Items[Result].Stats.ShedDropped := 0;
end;

procedure RelayStatsTableAddHandshake(var T: TRelayStatsTable;
  const ATransport, ATenant: string; AElapsedMs: Int64);
var
  I: Integer;
begin
  I := StatsEnsure(T, ATransport, ATenant);
  if I < 0 then
    Exit;
  T.Items[I].Stats := RelayStatsAddHandshake(T.Items[I].Stats, AElapsedMs);
end;

procedure RelayStatsTableAddReconnect(var T: TRelayStatsTable;
  const ATransport, ATenant: string);
var
  I: Integer;
begin
  I := StatsEnsure(T, ATransport, ATenant);
  if I < 0 then
    Exit;
  T.Items[I].Stats := RelayStatsAddReconnect(T.Items[I].Stats);
end;

procedure RelayStatsTableAddIsReplay(var T: TRelayStatsTable;
  const ATransport, ATenant: string);
var
  I: Integer;
begin
  I := StatsEnsure(T, ATransport, ATenant);
  if I < 0 then
    Exit;
  T.Items[I].Stats := RelayStatsAddIsReplay(T.Items[I].Stats);
end;

procedure RelayStatsTableAddShed(var T: TRelayStatsTable;
  const ATransport, ATenant: string);
var
  I: Integer;
begin
  I := StatsEnsure(T, ATransport, ATenant);
  if I < 0 then
    Exit;
  T.Items[I].Stats := RelayStatsAddShed(T.Items[I].Stats);
end;

function RelayStatsTableGet(const T: TRelayStatsTable;
  const ATransport, ATenant: string): TRelayTenantStats;
var
  I: Integer;
begin
  I := StatsFind(T, ATransport, ATenant);
  if I < 0 then
  begin
    Result.Handshakes := 0;
    Result.HandshakeMsTotal := 0;
    Result.Reconnects := 0;
    Result.IsReplayDeduped := 0;
    Result.ShedDropped := 0;
    Exit;
  end;
  Result := T.Items[I].Stats;
end;

function RelayStatsTableKeyCount(const T: TRelayStatsTable): Integer;
begin
  Result := Length(T.Items);
end;

function RelayNormalizeTenant(const ATenant: string): string;
begin
  Result := Trim(ATenant);
end;

procedure RelayStatsRecordHandshake(const ATransport, ATenant: string;
  AElapsedMs: Int64);
begin
  StatsMu.Acquire;
  try
    RelayStatsTableAddHandshake(GStatsTable, ATransport, ATenant, AElapsedMs);
  finally
    StatsMu.Release;
  end;
end;

procedure RelayStatsRecordReconnect(const ATransport, ATenant: string);
begin
  StatsMu.Acquire;
  try
    RelayStatsTableAddReconnect(GStatsTable, ATransport, ATenant);
  finally
    StatsMu.Release;
  end;
end;

procedure RelayStatsRecordIsReplay(const ATransport, ATenant: string);
begin
  StatsMu.Acquire;
  try
    RelayStatsTableAddIsReplay(GStatsTable, ATransport, ATenant);
  finally
    StatsMu.Release;
  end;
end;

procedure RelayStatsRecordShed(const ATransport, ATenant: string);
begin
  StatsMu.Acquire;
  try
    RelayStatsTableAddShed(GStatsTable, ATransport, ATenant);
  finally
    StatsMu.Release;
  end;
end;

function RelayStatsSnapshot(const ATransport,
  ATenant: string): TRelayTenantStats;
begin
  StatsMu.Acquire;
  try
    Result := RelayStatsTableGet(GStatsTable, ATransport, ATenant);
  finally
    StatsMu.Release;
  end;
end;

procedure RelayStatsReset;
begin
  StatsMu.Acquire;
  try
    SetLength(GStatsTable.Items, 0);
    GStatsTable.DroppedKeys := 0;
    GUnknownTransportDrops := 0;
  finally
    StatsMu.Release;
  end;
end;

procedure RelayStatsRecordUnknownTransport;
begin
  StatsMu.Acquire;
  try
    Inc(GUnknownTransportDrops);
  finally
    StatsMu.Release;
  end;
end;

function RelayStatsUnknownTransportDrops: Int64;
begin
  StatsMu.Acquire;
  try
    Result := GUnknownTransportDrops;
  finally
    StatsMu.Release;
  end;
end;

function RelayStatsDroppedKeys: Int64;
begin
  StatsMu.Acquire;
  try
    Result := GStatsTable.DroppedKeys;
  finally
    StatsMu.Release;
  end;
end;

function RelayStatsKeyCount: Integer;
begin
  StatsMu.Acquire;
  try
    Result := Length(GStatsTable.Items);
  finally
    StatsMu.Release;
  end;
end;

end.
