unit code888.server.relay.link;

{**
 * server/relay.link — 出站 WSS 常驻 link（R3 L2，server 单模块）。
 *
 * 薄编排：relay.pas 纯算（RelayBackoffSec/RelayHeartbeatKeepsAlive）+
 * core `ConnectWebSocket` facade 出站（与 relay.dial 同门面，不扩 dial
 * 为常驻，dial 保留首跳/回环门测）。禁 QUIC，禁每消息/每次重拨建线程。
 *
 * 单常驻线程：Connect→Read/Ping→BackoffSleep(RelayBackoffSec+jitter)→
 * Heartbeat(15s)；重拨等待经 IEvent 可中断睡眠（不忙轮询）；Shutdown
 * 三重唤醒（event+cancel+close）即时退出。线程唯一，Start 内一次创建。
 *
 * 缺席即不出站：RelayOutboundEnabled 为 False 时 Start 为无操作，daemon
 * 行为与旧版一致（只入站）。来源回退链：flag > env > 缺席。
 *
 * 锁序冻结（R-series）：LinkMu 为外层，StatsMu/AuditMu 为内层，单向不交叉；
 * Stop 先放 LinkMu 再 join 线程（join 持锁即死锁）。agent 线程只取内层两锁，
 * 不碰 LinkMu。
 * 单例语义冻结（L-TD）：进程单常驻 link；统计键以 (transport 落定值,
 * tenant) 区分，不增实例参数；`RelayStatsReset/RelayAuditReset` 为测试与
 * 运维复位点，并行套件串行复位。Stop 顺序冻结 Abort→wake→join；
 * 关停预算归 daemon 另刀，本单元不另起看门线程。
 * 生效值接线指针（L-TB）：`hub.backoff_s`/`hub.heartbeat_s` 解析由 config
 * 纯判定 cover，落 link 生效（退避窗/15s ping 改参）归 daemon 另刀；
 * 本单元退避硬编码 1..60s、ping 常量 15s 行为零变。
 * 传输归一分工：config 做 schema 钳制（`HubTransportNormalize`），本单元做
 * 生效落定（`RelayTransportEffective`）；双向引用对方 CONTRACT 节，不合并。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv;

const
  { env 回退键（config env 双下划线口径：CODE888_HUB__*，见 config CONTRACT §19；
    flag > env > 缺席）。 }
  kRelayLinkHubUrlEnv = 'CODE888_HUB__URL';
  kRelayLinkHubTicketEnv = 'CODE888_HUB__TICKET';
  kRelayLinkTenantEnv = 'CODE888_HUB__TENANT';
  { 重拨 jitter 窗（ms；= relay.pas kRelayJitterWindowMs，散射核归
    relay.pas RelayJitterMs，本函数为兼容转发）。 }
  kRelayLinkMaxJitterMs = 500;
  kRelayLinkAuthHeader = 'Authorization';
  kRelayLinkTenantHeader = 'X-Code888-Tenant';

type
  TRelayLinkConfig = record
    HubUrl: string;
    Ticket: string;
    Tenant: string;
    { 生效传输（config hub.transport 原值；空即 auto→wss，由
      RelayTransportEffective 落定；仅统计/审计键用，不改拨号）。 }
    Transport: string;
  end;

{ 缺席即不出站（空 url 即禁能；daemon 缺席时行为与旧版一致）。 }
function RelayOutboundEnabled(const AHubUrl: string): Boolean; inline;
{ 回退链纯核：flag > env > 缺席（env 由调用方注入，保持门测 hermetic）。 }
function ResolveRelayOutboundWithEnv(const AFlagUrl, AFlagTicket, AFlagTenant,
  AEnvUrl, AEnvTicket, AEnvTenant: string): TRelayLinkConfig;
{ 回退链：flag > env(CODE888_HUB__URL/TICKET/TENANT) > 缺席。 }
function ResolveRelayOutbound(const AFlagUrl, AFlagTicket,
  AFlagTenant: string): TRelayLinkConfig;
{ 传输生效值（纯函数；auto/空→wss 缺省；quic 透传由门裁，不静默回落；
  未知串→''，由门拒）。 }
function RelayTransportEffective(const ATransport: string): string;
{ QUIC 门面可用性单源（纯函数，无 IO 无锁；本轮恒 False，到达刀接 core
  探测，规格见 bridge §4.2；调用方一律经此函数，不硬编码常量）。 }
function QuicFacadeAvailable: Boolean; inline;
{ 传输启动门（纯函数；True=放行，False+AErr=启动拒退出码 3；
  quic 无门面（AQuicAvailable=False）即拒，未知串即拒）。 }
function RelayTransportGate(const ATransport: string; AQuicAvailable: Boolean;
  out AErr: string): Boolean;
{ 确定性 jitter（0..499ms；同 attempt 同值，跨 attempt 散开，无 RNG）。 }
function RelayLinkJitterMs(AAttempt: Integer): Integer;
{ 重拨等待（RelayBackoffSec*1000+jitter；attempt 越界由纯面钳制）。 }
function RelayLinkBackoffMs(AAttempt: Integer): Int64;
{ 心跳到期（上次 Ping 距今 >= 15s；时钟回拨永假，fail-safe）。 }
function RelayLinkPingDue(const ALastPingMs, ANowMs: QWord): Boolean; inline;
{ 租户透传判定（签发租户非空且等于路由租户；空/越租一律拒绝）。 }
function RelayTenantAllows(const AIssuedTenant, ARouteTenant: string): Boolean; inline;

{ 起常驻线程（禁能/已运行即无操作；线程内自循环重拨，不另建线程）。 }
procedure RelayLinkStart(const AConfig: TRelayLinkConfig);
{ 停常驻线程（幂等；event+cancel+close 三重唤醒后 join，有界返回）。 }
procedure RelayLinkStop;
function RelayLinkRunning: Boolean;
{ 累计重拨/拨号轮（运维可观测；GLinkMu 守护快照；dials=拨号轮数，
  握手失败的轮也计入，attempts=退避等待轮数）。 }
procedure RelayLinkStats(out AAttempts, ADials: Int64);
{ 本 link 统计键（transport 落定值 + tenant；供门测按精确键断言）。 }
procedure RelayLinkStatKey(out ATransport, ATenant: string);
{ D3 本地双端深化（S4/限额数据只收落定值）：本地 shed 落租户桶纯面。
  hub 真对端路径不动；本地 D37 shed 发生时调用方以 (Transport 落定值,
  tenant) 记 ShedDropped 一笔，供送达等式/限额可观测配对读。零 IO。
  未知串落定为空即 no-op（启动门已拒，未知不建空 transport 桶）。 }
procedure RelayLinkRecordLocalShed(const ATransport, ATenant: string);

implementation

uses
  nextpas.core.sync,
  nextpas.core.platform.thread,
  nextpas.core.time,
  nextpas.core.time.cpu,
  nextpas.core.http,
  nextpas.core.http.base,
  nextpas.core.http.websocket,
  nextpas.core.os.env,
  code888.server.relay,
  code888.server.relay.stats,
  code888.server.relay.audit;

var
  GLinkMu: INativeMutex;
  GLinkThread: TPlatformThreadHandle;
  GLinkHasThread: Boolean = False;
  GLinkStop: IEvent;
  GLinkCancel: IHttpCancelToken;
  GLinkSock: IWebSocket;
  GLinkCfg: TRelayLinkConfig;
  GLinkAttempts, GLinkDials: Int64;

function LinkMu: INativeMutex;
begin
  if GLinkMu = nil then
    GLinkMu := Mutex;
  Result := GLinkMu;
end;

function RelayOutboundEnabled(const AHubUrl: string): Boolean; inline;
begin
  Result := Trim(AHubUrl) <> '';
end;

function ResolveRelayOutboundWithEnv(const AFlagUrl, AFlagTicket, AFlagTenant,
  AEnvUrl, AEnvTicket, AEnvTenant: string): TRelayLinkConfig;
begin
  if Trim(AFlagUrl) <> '' then
    Result.HubUrl := Trim(AFlagUrl)
  else
    Result.HubUrl := Trim(AEnvUrl);
  if Trim(AFlagTicket) <> '' then
    Result.Ticket := Trim(AFlagTicket)
  else
    Result.Ticket := Trim(AEnvTicket);
  if Trim(AFlagTenant) <> '' then
    Result.Tenant := Trim(AFlagTenant)
  else
    Result.Tenant := Trim(AEnvTenant);
end;

function ResolveRelayOutbound(const AFlagUrl, AFlagTicket,
  AFlagTenant: string): TRelayLinkConfig;
begin
  Result := ResolveRelayOutboundWithEnv(AFlagUrl, AFlagTicket, AFlagTenant,
    GetEnv(kRelayLinkHubUrlEnv), GetEnv(kRelayLinkHubTicketEnv),
    GetEnv(kRelayLinkTenantEnv));
end;

function RelayLinkJitterMs(AAttempt: Integer): Integer;
begin
  { 单源：散射核归 relay.pas，窗 0..499ms 本侧保持（门测窗断言依此）。 }
  if AAttempt < 0 then
    AAttempt := 0;
  Result := RelayJitterMs(AAttempt);
end;

{ L5 传输档（config hub.transport 口径：auto 缺省；quic 后继 opt-in，
  core 门面未到前默认路径只有 WSS/TCP，见 codeServer888 §5）。
  Transport 仅统计/审计键用，拨号恒 WSS（ConnectWebSocket），到达刀再分流，
  本轮不抽象（YAGNI，见 bridge §4.2）。 }
function QuicFacadeAvailable: Boolean; inline;
begin
  { 到达刀接 core 探测（bridge §4.2 落定 facade 名 + pin 模板）；本轮恒 False，
    serverops/daemon/test 同源调用，行为与旧恒 False 逐字节一致。 }
  Result := False;
end;

function RelayTransportEffective(const ATransport: string): string;
var
  K: string;
begin
  K := LowerCase(Trim(ATransport));
  if K = '' then
    K := 'auto';
  if K = 'auto' then
    Exit('wss');
  if (K = 'wss') or (K = 'quic') or (K = 'tcp') then
    Exit(K);
  Result := '';
end;

function RelayTransportGate(const ATransport: string; AQuicAvailable: Boolean;
  out AErr: string): Boolean;
var
  Eff: string;
begin
  AErr := '';
  Eff := RelayTransportEffective(ATransport);
  if Eff = '' then
  begin
    AErr := 'unknown hub.transport (want auto|wss|quic|tcp)';
    Exit(False);
  end;
  if (Eff = 'quic') and (not AQuicAvailable) then
  begin
    AErr := 'hub.transport=quic unavailable (no QUIC facade; use wss|tcp)';
    Exit(False);
  end;
  Result := True;
end;

function RelayLinkBackoffMs(AAttempt: Integer): Int64;
begin
  { 单源：完整等待归 relay.pas（无服务端 hint 即 -1，行为与旧式一致）。 }
  Result := RelayReconnectDelayMs(AAttempt, -1);
end;

function RelayLinkPingDue(const ALastPingMs, ANowMs: QWord): Boolean; inline;
begin
  if ANowMs < ALastPingMs then
    Exit(False);
  Result := (ANowMs - ALastPingMs) >= QWord(kRelayHeartbeatSec) * 1000;
end;

function RelayTenantAllows(const AIssuedTenant, ARouteTenant: string): Boolean; inline;
begin
  Result := (AIssuedTenant <> '') and (AIssuedTenant = ARouteTenant);
end;

function LinkStopped: Boolean;
begin
  Result := (GLinkStop <> nil) and GLinkStop.IsSet;
end;

{ 可中断睡眠（True=被 Stop 唤醒；False=超时未停，调用方继续重拨）。 }
function LinkSleepInterruptible(AWaitMs: Int64): Boolean;
begin
  Result := True;
  if GLinkStop = nil then
    Exit;
  if AWaitMs <= 0 then
    Exit(LinkStopped);
  Result := GLinkStop.WaitTimeout(TDuration.FromMilliseconds(AWaitMs));
end;

{ 本 link 统计键：transport 取配置落定值（空即 auto→wss），tenant 取
  配置租户（Trim；空即本地直连键）。拨号/统计/审计三处同键，不漂移。 }
function LinkStatTransport: string;
begin
  Result := RelayTransportEffective(GLinkCfg.Transport);
end;

function LinkStatTenant: string;
begin
  Result := Trim(GLinkCfg.Tenant);
end;

procedure RelayLinkStatKey(out ATransport, ATenant: string);
begin
  LinkMu.Acquire;
  try
    ATransport := LinkStatTransport;
    ATenant := LinkStatTenant;
  finally
    LinkMu.Release;
  end;
end;

procedure RelayLinkRecordLocalShed(const ATransport, ATenant: string);
var
  LEff: string;
begin
  LEff := RelayTransportEffective(ATransport);
  if LEff = '' then
    Exit;
  RelayStatsRecordShed(LEff, Trim(ATenant));
end;

{ 单次拨号会话：阻塞 Read 直到断链/被停；Ping 到期即发，不另起线程。
  停机语义（L5 法医行）：Stop 先 Abort 本连接传输（读侧 ReadMessage 即刻
  以传输错误退出），再 wake 等待线程；cancel token 只负责建连/握手期可中断，
  不单独唤醒长持 Read（core ws 读侧只认传输关，不认 token）。
  关连接 Close 只发 close 帧不断传输（core Close 语义，见其实现注记）——读侧
  退出靠 Abort 关传输（Stop 路径）或对端 close 帧/FIN，不靠本端 Close。 }
procedure RelayLinkDialOnce;
var
  LOpt: TWebSocketOptions;
  LSock: IWebSocket;
  LLastPingMs, LNowMs: QWord;
  LEmpty: TBytes;
  LDialStartMs, LDialElapsedMs: Int64;
  LStatTransport, LStatTenant: string;
begin
  LOpt := TWebSocketOptions.Default;
  if GLinkCancel <> nil then
    LOpt := LOpt.WithCancelToken(GLinkCancel);
  if RelayDialBearerValue(GLinkCfg.Ticket) <> '' then
    LOpt := LOpt.WithHeader(kRelayLinkAuthHeader,
      RelayDialBearerValue(GLinkCfg.Ticket));
  if RelayDialTenantValue(GLinkCfg.Tenant) <> '' then
    LOpt := LOpt.WithHeader(kRelayLinkTenantHeader,
      RelayDialTenantValue(GLinkCfg.Tenant));
  LStatTransport := LinkStatTransport;
  LStatTenant := LinkStatTenant;
  LDialStartMs := GetTickCount64;
  try
    LSock := ConnectWebSocket(GLinkCfg.HubUrl, LOpt);
  except
    on E: TObject do
    begin
      { 建连失败审计（L-TD：失败轮无握手记数，但重连意图可查；
        kind 复用 reconnect，hub 归类 route 不变，零新统计键）。 }
      RelayAuditEmit(rakReconnect, LStatTransport, LStatTenant, 'dial fail',
        QWord(GetTickCount64));
      Exit;
    end;
  end;
  LDialElapsedMs := GetTickCount64 - LDialStartMs;
  if LDialElapsedMs < 0 then
    LDialElapsedMs := 0;
  { §5a 统计：握手耗时按（transport, tenant）分列记（失败轮不记，只记
    attempts 侧重连；均值由 RelayStatsAvgHandshakeMs 派生）。 }
  RelayStatsRecordHandshake(LStatTransport, LStatTenant, LDialElapsedMs);
  RelayAuditEmit(rakConnect, LStatTransport, LStatTenant, 'dial ok',
    QWord(GetTickCount64));
  { 拨号计数：连接既立即记一轮（Stop/断链只影响本轮存续，不回扣计数；
    法医口径：dials = 拨号轮数，attempts = 退避等待轮数）。 }
  LinkMu.Acquire;
  try
    GLinkSock := LSock;
    Inc(GLinkDials);
  finally
    LinkMu.Release;
  end;
  try
    LLastPingMs := QWord(GetTickCount64);
    SetLength(LEmpty, 0);
    while (not LinkStopped) and LSock.IsOpen do
    begin
      try
        { 透传帧内容归上层路由（L3a），本刀只保活不断链，结果直接丢弃。
          转发准入分界见 RelayForwardDecision（relay.pas，§13.4 hub 只转）；
          转发实现刀必须带出站有界队列 + 满时 shed（帽随真桶冻结），
          本刀不预建队列。 }
        LSock.ReadMessage;
      except
        on E: TObject do
          Break;
      end;
      LNowMs := QWord(GetTickCount64);
      { 空闲驱逐窗内有心跳即续命：每 15s 一 Ping，窗语义见纯面门测。 }
      if RelayLinkPingDue(LLastPingMs, LNowMs) then
      begin
        try
          LSock.Ping(LEmpty);
        except
          on E: TObject do
            Break;
        end;
        LLastPingMs := LNowMs;
      end;
    end;
    { 对端先断（非 Stop 路径）即记 disconnect（Stop 路径不记：停机是操作
      意图，重连只记 attempts 侧；审计只记传输事实）。 }
    if not LinkStopped then
      RelayAuditEmit(rakDisconnect, LStatTransport, LStatTenant,
        'peer closed', QWord(GetTickCount64));
  finally
    try
      LSock.Close(1000, '');
    except
      on E: TObject do
        ;
    end;
    LinkMu.Acquire;
    try
      GLinkSock := nil;
    finally
      LinkMu.Release;
    end;
  end;
end;

function RelayLinkProc(AData: Pointer): Pointer; cdecl;
var
  LAttempt: Integer;
  LWaitMs: Int64;
begin
  Result := nil;
  LAttempt := 0;
  repeat
    if LinkStopped then
      Break;
    RelayLinkDialOnce;
    if LinkStopped then
      Break;
    LWaitMs := RelayLinkBackoffMs(LAttempt);
    Inc(LAttempt);
    LinkMu.Acquire;
    try
      Inc(GLinkAttempts);
    finally
      LinkMu.Release;
    end;
    { §5a 重连次数按（transport, tenant）分列记（与 attempts 同步，
      握手失败轮亦记：重拨等待即重连意图）。 }
    RelayStatsRecordReconnect(LinkStatTransport, LinkStatTenant);
    RelayAuditEmit(rakReconnect, LinkStatTransport, LinkStatTenant,
      'backoff round', QWord(GetTickCount64));
    if LinkSleepInterruptible(LWaitMs) then
      Break;
  until False;
end;

procedure RelayLinkStart(const AConfig: TRelayLinkConfig);
begin
  if not RelayOutboundEnabled(AConfig.HubUrl) then
    Exit;
  LinkMu.Acquire;
  try
    if GLinkHasThread then
      Exit;
    GLinkCfg := AConfig;
    GLinkStop := Event(True);
    GLinkCancel := NewHttpCancelToken;
    GLinkAttempts := 0;
    GLinkDials := 0;
    GLinkSock := nil;
    if platform_thread_create(GLinkThread, @RelayLinkProc, nil) <> 0 then
    begin
      GLinkStop := nil;
      GLinkCancel := nil;
      Exit;
    end;
    GLinkHasThread := True;
  finally
    LinkMu.Release;
  end;
end;

procedure RelayLinkStop;
var
  LHas: Boolean;
  LThread: TPlatformThreadHandle;
  LSock: IWebSocket;
  LDummy: Pointer;
begin
  LinkMu.Acquire;
  try
    LHas := GLinkHasThread;
    LThread := GLinkThread;
    LSock := GLinkSock;
    if GLinkStop <> nil then
      GLinkStop.SetEvent;
    if GLinkCancel <> nil then
      GLinkCancel.Cancel;
  finally
    LinkMu.Release;
  end;
  if not LHas then
    Exit;
  { 先 Abort 本连接传输（读侧即刻出错退出），再 wake 等待线程。
    顺序关键：Close 只发 close 帧不断传输（core 语义），长持 Read 的线程
    永不退出（L5 tcp 回环实测挂死取证；join 无超时会卡死 daemon 关停）。
    Abort 关底层 TCP，parked ReadMessage 即刻以传输错误唤醒（core worktree
    反哺 cde9d75，门测 48+12 绿 + 本仓回环探针 50ms 唤醒）。 }
  try
    if LSock <> nil then
      LSock.Abort;
  except
    on E: TObject do
      ;
  end;
  try
    platform_thread_join(LThread, LDummy);
  finally
    LinkMu.Acquire;
    try
      GLinkHasThread := False;
      GLinkSock := nil;
      GLinkCancel := nil;
      GLinkStop := nil;
    finally
      LinkMu.Release;
    end;
  end;
end;

function RelayLinkRunning: Boolean;
begin
  LinkMu.Acquire;
  try
    Result := GLinkHasThread;
  finally
    LinkMu.Release;
  end;
end;

procedure RelayLinkStats(out AAttempts, ADials: Int64);
begin
  LinkMu.Acquire;
  try
    AAttempts := GLinkAttempts;
    ADials := GLinkDials;
  finally
    LinkMu.Release;
  end;
end;

end.
