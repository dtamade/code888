unit code888.server.relay.link;

{**
 * server/relay.link — 出站 WSS 常驻 link（R3 L2，server 单模块）。
 *
 * 薄编排：relay.pas 纯算（RelayBackoffSec/RelayHeartbeatKeepsAlive）+
 * core `ConnectWebSocket` facade 出站（与 relay.dial 同门面，不扩 dial
 * 为常驻，dial 保留首跳/回环门测）。禁 QUIC，禁每消息/每次重拨建线程。
 *
 * 单常驻线程 + 看守：Connect→Read/Ping→BackoffSleep(RelayBackoffSec+jitter)→
 * Heartbeat(15s)；重拨等待经 IEvent 可中断睡眠（不忙轮询）；Shutdown
 * 三重唤醒（event+cancel+close）即时退出。主线程唯一，Start 内一次创建；
 * 看守唯一，与主线程同存续期（5s 切片查存活到期即先 Cancel 建连 token
 * 再 Abort 当前传输 parked 读，Stop 同机制；Cancel 为唯一可靠唤醒
 * （waitable token 唤醒管，Abort 关 fd 唤不醒 parked poll）；
 * 禁每消息/每次重拨建线程）。毒化 token 由 DialOnce 在挂载时按
 * IsCanceled 换新（Proc 睡前换新为辅；睡眠窗内看守仍可再毒化，
 * 挂载时换新是唯一关口；stale-cancel 永不到 Connect）。
 *
 * 入站记活只认入站数据/关闭帧（core ReadMessage 吞 Pong，Ping 发送不记活；
 * 静默健康链到期亦拆后重拨，fail-safe，票据窗内重握手零影响）。
 *
 * 缺席即不出站：RelayOutboundEnabled 为 False 时 Start 为无操作，daemon
 * 行为与旧版一致（只入站）。来源回退链：flag > env > 缺席。
 *
 * 锁序冻结（R-series）：LinkMu 为外层，StatsMu/AuditMu 为内层，单向不交叉；
 * Stop 先放 LinkMu 再 join 线程（join 持锁即死锁）。agent 线程只取内层两锁，
 * 不碰 LinkMu。
 * 配置守卫（补刀）：GLinkCfg 只在无线程时写（Start 内 HasThread 先行返回），
 * 运行中无并发写；读侧直读无锁，以 Start/Stop（create/join）为同步点。
 * 关停收敛（补刀）：DialOnce 赋值后自检 LinkStopped，已停即自行关连接清位，
 * 不依赖 Stop 快照时序，join 无挂死窗口。
 * 单例语义冻结（L-TD）：进程单常驻 link；统计键以 (transport 落定值,
 * tenant) 区分，不增实例参数；`RelayStatsReset/RelayAuditReset` 为测试与
 * 运维复位点，并行套件串行复位。Stop 顺序冻结 Abort→wake→join；
 * 关停预算归 daemon 另刀，本单元不另起看门线程。
 * 生效值接线（L5-④ F-T3 已打通）：`hub.backoff_s`/`hub.heartbeat_s`
 * 解析由 config 纯判定 cover，落 link 生效经 `RelayLinkNormalizeConfig`
 *（daemon 双入口随 `ACfg.hub.*` 装配，缺席走缺省 1/60/15；主循环退避与
 * 心跳均读生效值，旧缺省行为逐字节一致）。
 * 传输归一分工：config 做 schema 钳制（`HubTransportNormalize`），本单元做
 * 生效落定（`RelayTransportEffective`）；双向引用对方 CONTRACT 节，不合并。
 * 术语冻结（M14-L5-②）：入站称 `daemon --addr/--port` 监听绑定，出站称
 * `hub.transport` 落定键；Transport 仅统计/审计键用，拨号恒 WSS，到达刀再分流，本轮不抽象。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.http.websocket,
  code888.config,
  code888.server.relay;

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
  { 看守切片（ms；到期检查节拍；重拨延迟仍走退避+jitter）。 }
  kRelayWatchIntervalMs = 5000;

type
  TRelayLinkConfig = record
    HubUrl: string;
    Ticket: string;
    Tenant: string;
    { 生效传输（config hub.transport 原值；空即 auto→wss，由
      RelayTransportEffective 落定；仅统计/审计键用，不改拨号）。 }
    Transport: string;
    { 生效退避/心跳（L5-④ F-T3：纯数据；0/越界=缺省，经
      RelayLinkNormalizeConfig 落定；缺省 1/60/15，与旧硬编码一致）。 }
    BackoffBaseSec: Integer;
    BackoffMaxSec: Integer;
    HeartbeatSec: Int64;
  end;

{ 缺席即不出站（空 url 即禁能；daemon 缺席时行为与旧版一致）。 }
function RelayOutboundEnabled(const AHubUrl: string): Boolean; inline;
{ 回退链纯核：flag > env > 缺席（env 由调用方注入，保持门测 hermetic）。 }
function ResolveRelayOutboundWithEnv(const AFlagUrl, AFlagTicket, AFlagTenant,
  AEnvUrl, AEnvTicket, AEnvTenant: string): TRelayLinkConfig;
{ 回退链：flag > env(CODE888_HUB__URL/TICKET/TENANT) > 缺席。 }
function ResolveRelayOutbound(const AFlagUrl, AFlagTicket,
  AFlagTenant: string): TRelayLinkConfig;
{ 生效值落定（L5-④ F-T3：三字段越界走缺省 1/60/15，Base>Max 收敛为 Max；
  字符串四字段不动；Resolve* 与 Start 均调用，缺席行为零变）。 }
procedure RelayLinkNormalizeConfig(var AConfig: TRelayLinkConfig);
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
{ 确定性 jitter（0..499ms；U-T3 收敛：散射核单源归 relay.pas
  RelayJitterMs，本函数为兼容薄转调；新代码直接调 RelayJitterMs，
  本函数保留供既有门测，不再新增调用）。 }
function RelayLinkJitterMs(AAttempt: Integer): Integer;
{ 重拨等待（U-T3 收敛：完整等待单源归 relay.pas RelayReconnectDelayMs，
  本函数为缺省值兼容薄转调；新代码走 RelayLinkBackoffMsFor 生效值，
  本函数保留供既有门测，不再新增调用）。 }
function RelayLinkBackoffMs(AAttempt: Integer): Int64;
{ 生效重拨等待（L5-④ F-T3：显式配置的纯函数，无全局读；主循环取本函数
  配 GLinkCfg，门测直接传参断言偏置）。 }
function RelayLinkBackoffMsFor(const AConfig: TRelayLinkConfig;
  AAttempt: Integer): Int64;
{ 传输重建等待（L5-④ F-T5：握手前失败走本窗；转调纯面，无全局读）。 }
function RelayLinkRebuildMs(AAttempt: Integer): Int64;
{ 心跳到期（U-T3 收敛：缺省 15s 语义单源归 relay.pas RelayPingDueParam，
  本函数为缺省值兼容内联；主循环走 RelayLinkPingDueFor 生效值，
  本函数保留供既有门测，不再新增调用；时钟回拨永假，fail-safe）。 }
function RelayLinkPingDue(const ALastPingMs, ANowMs: QWord): Boolean; inline;
{ 生效心跳到期（L5-④ F-T3：显式配置的纯函数；主循环取本函数配 GLinkCfg）。 }
function RelayLinkPingDueFor(const AConfig: TRelayLinkConfig;
  ALastPingMs, ANowMs: QWord): Boolean;
{ 租户透传判定（签发租户非空且等于路由租户；空/越租一律拒绝）。 }
function RelayTenantAllows(const AIssuedTenant, ARouteTenant: string): Boolean; inline;

{ 起常驻线程 + 看守线程（禁能/已运行即无操作；主线程内自循环重拨，
  看守 5s 切片查到期即 Abort；看守与主线程同存续期，非每重拨建）。 }
procedure RelayLinkStart(const AConfig: TRelayLinkConfig);
{ 停常驻线程 + 看守（幂等；event+cancel+close 三重唤醒后 join，有界返回；
  心跳测试缝复位）。 }
procedure RelayLinkStop;
function RelayLinkRunning: Boolean;
{ 出站 cursor 设置（H-T4：空即不组头）。 }
procedure RelayLinkSetCursor(const ACursor: string);
{ 心跳测试缝（H-T2：>0 即覆盖缺省 15s 驱逐节拍；Stop 复位 0；生产恒 0）。 }
procedure RelayLinkSetHeartbeatSecForTest(AHeartbeatSec: Int64);
{ 健康闩读面（测试缝：读不清零；Proc 消费后清零）。 }
function RelayLinkHealthyLatched: Boolean;
{ 看守心跳读面（诊断缝：看守切片存活计数；生产只增不读）。 }
function RelayLinkWatchBeats: Int64;
{ 出站入队（H-T3：三门内执行——租户允许 + 方法可重放 + 载荷 64KiB，
  即 RelayForwardDecision 原样；门拒静默 False 不记 shed，
  满拒才 False + shed 记数审计）。 }
function RelayLinkEnqueue(const AMethod, AFrameId, APayload: string;
  ATenantAllowed: Boolean): Boolean;
function RelayLinkOutboxDepth: Integer;
{ 出队一帧（H-T3：空即 False；写成由调用方记未 ack，写败前端回补）。 }
function RelayLinkDrain(out AFrameId, APayload: string): Boolean;
{ 写败回补（H-T3：回队首；调用方写异常路径用）。 }
procedure RelayLinkRequeueFront(const AFrameId, APayload: string);
{ 写成记未 ack（H-T3：记发送 id；窗满丢最旧记数）。 }
procedure RelayLinkNoteSent(const AFrameId: string);
{ ack 截断（H-T4：命中即截断，返回 True；未命中 False）。 }
function RelayLinkNoteAck(const AAckId: string): Boolean;
{ 首帧 verdict 直驱缝（H-T5：分类即审计——鉴权拒记 route 不复位，
  网络错记 reconnect，正常关记 disconnect；接受证明 + 健康达标即闩；
  DialOnce 对传输可分类直调本缝，应用层 -32000 由入站帧消费者调缝，
  见 RelayLinkSetInboundFunc + RelayLinkNoteAppCode）。 }
procedure RelayLinkNoteFirstVerdict(AVerdict: TRelayFirstVerdict;
  AAccepted: Boolean; AHealthyMs: Int64);
{ 应用层 code 直驱缝（U-T1：帧消费者解出 JSON-RPC error code 后调本缝；
  -32000 即鉴权拒（记 rakRoute + 不复位），余下走传输三分；
  无帧消费者时 DialOnce 传硬编码 0（旧行为）。零 IO，锁外审计）。 }
procedure RelayLinkNoteAppCode(ACode: Int64; AIsCloseFrame: Boolean;
  AAccepted: Boolean; AHealthyMs: Int64);
{ 入站帧消费者装配（U-T1：daemon/测试注入帧消费者；nil 即旧保活行为；
  只在无线程时写（与 GLinkCfg 同守卫），运行中无并发写；读侧 LinkMu 外
  快照函数值后锁外调用，不持锁入消费者）。 }
procedure RelayLinkSetInboundFunc(AFunc: TRelayInboundFunc);
{ 入站投递直调单元（U-T1：读循环同路（RelayLinkDialOnce 内同调），门测以
  伪 TWebSocketFrame 直驱，不真拨；锁外快照消费者后锁外调用；无消费者
  即 False；文本/二进制帧载荷原文交消费者；关闭帧不交（传输面已处理）；
  消费者异常吞掉即 False）。 }
function RelayLinkDeliverInbound(const AFrame: TWebSocketFrame): Boolean;
{ 响应帧出向 tap（U-T1：引擎侧响应/事件帧经响应准入（租户允许 + 64KiB，
  无方法门）入队；门拒静默 False，满拒才 tenant-relay shed 记数审计；
  转发默认关（无 tap 调用=空队零行为）。调用方按 LinkStatTenant 取租户，
  空租户即本地聚合键语义不变）。 }
function RelayLinkEnqueueResponse(const AFrameId, APayload: string): Boolean;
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
  nextpas.core.bytes.ops.text,
  nextpas.core.os.env,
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
  GLinkCursor: string = '';
  GLinkHealthy: Boolean = False;
  GLinkReaped: Boolean = False;
  GLinkHeartbeatOverride: Int64 = 0;
  GLinkWatchBeats: Int64 = 0;
  GLinkAttempts, GLinkDials: Int64;
  GLinkOutbox: TRelayOutbox;
  GLinkUnacked: TRelayUnackedWindow;
  GLinkWatch: TPlatformThreadHandle;
  GLinkHasWatch: Boolean = False;
  GLinkActivityMs: QWord = 0;
  { U-T1 入站消费者槽：nil 即旧保活；只在无线程时写（与 GLinkCfg 同守卫），
    Stop 清槽；读侧快照后锁外调用，不持锁入消费者。 }
  GLinkInbound: TRelayInboundFunc = nil;

function LinkMu: INativeMutex;
begin
  if GLinkMu = nil then
    GLinkMu := Mutex;
  Result := GLinkMu;
end;

{ 本 link 统计键：transport 取配置落定值（空即 auto→wss），tenant 取
  配置租户（Trim；空即本地直连键）。拨号/统计/审计三处同键，不漂移。 }
function LinkStatTransport: string;
begin
  Result := RelayTransportEffective(GLinkCfg.Transport);
end;

function LinkStatTenant: string;
begin
  Result := RelayNormalizeTenant(GLinkCfg.Tenant);
end;

{ 健康复位注记（H-T1：接受证明才调；Proc 侧消费后清零，只复位一次）。 }
procedure LinkNoteHealthy;
begin
  LinkMu.Acquire;
  try
    GLinkHealthy := True;
  finally
    LinkMu.Release;
  end;
end;

{ 记活（H-T2：入站数据/关闭帧即记；Ping 发送不记活，无证明）。 }
procedure LinkNoteActivity;
begin
  LinkMu.Acquire;
  try
    GLinkActivityMs := QWord(GetTickCount64);
  finally
    LinkMu.Release;
  end;
end;
function LinkActivityMs: QWord; forward;
function LinkConsumeReaped: Boolean; forward;
function LinkStopped: Boolean; forward;
function LinkSleepInterruptible(AWaitMs: Int64): Boolean; forward;

function LinkActivityMs: QWord;
begin
  LinkMu.Acquire;
  try
    Result := GLinkActivityMs;
  finally
    LinkMu.Release;
  end;
end;

{ 看守拆环消费（看守置位后 DialOnce 读清一次；避免重复审计）。 }
function LinkConsumeReaped: Boolean;
begin
  LinkMu.Acquire;
  try
    Result := GLinkReaped;
    GLinkReaped := False;
  finally
    LinkMu.Release;
  end;
end;

{ 看守线程（H-T2：link 存续期唯一；5s 切片查到期即先 Cancel 建连 token
  再 Abort 当前传输 + 记 'liveness reap'；Cancel 为唯一可靠唤醒：
  core 读侧为 poll_or_wake 无限等待 + waitable token 唤醒管，
  Cancel 即醒 parked 读（~10ms），Abort 关 fd 唤不醒 parked poll
  （POLLNVAL 重入/复用 fd 仍 park，实测 4 次 Abort 仍驻留）；
  token 单轮语义：Cancel 毒化本轮 token，下一轮 Proc 按 IsCanceled
  换新（refresh-if-canceled），stale-cancel 永不到 ConnectWebSocket；
  快照后 Cancel/Abort/审计均在锁外，锁序不变；读 30s 窗为后备，
  到期前看守先拆）。 }
function RelayLinkWatchProc(AData: Pointer): Pointer; cdecl;
var
  LSock: IWebSocket;
  LActivity: QWord;
  LBeat: Int64;
  LT, LN: string;
  LCancel: IHttpCancelToken;
begin
  Result := nil;
  repeat
    if LinkSleepInterruptible(kRelayWatchIntervalMs) then
      Break;
    LinkMu.Acquire;
    try
      Inc(GLinkWatchBeats);
      LSock := GLinkSock;
      LCancel := GLinkCancel;
      LActivity := GLinkActivityMs;
      { 生效节拍与拨号读循环同源：测试缝覆盖否则走已归一化配置
        （算子 hub.heartbeat_s 界内值原样生效；锁内直读，避开
        缝函数重入 LinkMu）。 }
      if GLinkHeartbeatOverride > 0 then
        LBeat := GLinkHeartbeatOverride
      else
        LBeat := GLinkCfg.HeartbeatSec;
      if (LBeat < kRelayHeartbeatMinSec) or
        (LBeat > kRelayHeartbeatMaxSec) then
        LBeat := kRelayHeartbeatSec;
      LT := LinkStatTransport;
      LN := LinkStatTenant;
    finally
      LinkMu.Release;
    end;
    if not RelayLivenessShouldReap(LActivity, QWord(GetTickCount64), LBeat) then
      Continue;
    { 先 Cancel 后 Abort：Cancel 经 waitable 唤醒管即醒 parked 读；
      Abort 再拆传输（帧间隙/未 park 路径亦断）。顺序不可反：
      Abort 关 fd 后 parked poll 仍驻留（lcancel 先行是唯一拆环）。 }
    if LCancel <> nil then
      try
        LCancel.Cancel;
      except
        on E: TObject do
          ;
      end;
    if (LSock <> nil) and LSock.IsOpen then
      try
        LSock.Abort;
      except
        on E: TObject do
          ;
      end;
    LinkMu.Acquire;
    try
      GLinkReaped := True;
    finally
      LinkMu.Release;
    end;
    RelayStatsRecordReconnect(LT, LN);
    RelayAuditEmit(rakReconnect, LT, LN, 'liveness reap',
      QWord(GetTickCount64));
  until False;
end;

{ 出站 cursor 设置（H-T4：空即不组头；link 回退链之外，调用方显式供给）。 }
procedure RelayLinkSetCursor(const ACursor: string);
begin
  LinkMu.Acquire;
  try
    GLinkCursor := Trim(ACursor);
  finally
    LinkMu.Release;
  end;
end;

{ 生效心跳节拍（测试缝覆盖；无覆盖时走已归一化配置——算子
  hub.heartbeat_s 界内值（如 5s）原样生效，不恒为缺省 15s）。 }
function LinkEffHeartbeatSec: Int64;
begin
  LinkMu.Acquire;
  try
    if GLinkHeartbeatOverride > 0 then
      Exit(GLinkHeartbeatOverride);
    { GLinkCfg 只在 Start 内归一化后写入（界内残留原样），此处读到
      的恒为合法生效值；生产无覆盖时不再回落常量 15s。 }
    Result := GLinkCfg.HeartbeatSec;
  finally
    LinkMu.Release;
  end;
  { Start 前零记录兜底：越界（0/负/超上限）仍走缺省 15s，与归一化同口径。 }
  if (Result < kRelayHeartbeatMinSec) or
    (Result > kRelayHeartbeatMaxSec) then
    Result := kRelayHeartbeatSec;
end;

procedure RelayLinkSetHeartbeatSecForTest(AHeartbeatSec: Int64);
begin
  LinkMu.Acquire;
  try
    if AHeartbeatSec > 0 then
      GLinkHeartbeatOverride := AHeartbeatSec
    else
      GLinkHeartbeatOverride := 0;
  finally
    LinkMu.Release;
  end;
end;

function RelayLinkHealthyLatched: Boolean;
begin
  LinkMu.Acquire;
  try
    Result := GLinkHealthy;
  finally
    LinkMu.Release;
  end;
end;

function RelayLinkWatchBeats: Int64;
begin
  LinkMu.Acquire;
  try
    Result := GLinkWatchBeats;
  finally
    LinkMu.Release;
  end;
end;

{ 首帧 verdict 直驱缝（H-T5：分类即审计；接受证明 + 健康达标即闩）。 }
procedure RelayLinkNoteFirstVerdict(AVerdict: TRelayFirstVerdict;
  AAccepted: Boolean; AHealthyMs: Int64);
var
  LT, LN: string;
begin
  LinkMu.Acquire;
  try
    LT := LinkStatTransport;
    LN := LinkStatTenant;
    if AAccepted and RelayBackoffShouldReset(AHealthyMs, True) then
      GLinkHealthy := True;
  finally
    LinkMu.Release;
  end;
  case AVerdict of
    rfvAuthRejected:
      RelayAuditEmit(rakRoute, LT, LN, 'first frame auth rejected',
        QWord(GetTickCount64));
    rfvCleanClose:
      RelayAuditEmit(rakDisconnect, LT, LN, 'first frame clean close',
        QWord(GetTickCount64));
  else
    RelayAuditEmit(rakReconnect, LT, LN, 'first frame network error',
      QWord(GetTickCount64));
  end;
end;

{ 出站入队（H-T3：三门内执行；门拒静默 False，满拒才 shed 记数审计）。 }
function RelayLinkEnqueue(const AMethod, AFrameId, APayload: string;
  ATenantAllowed: Boolean): Boolean;
var
  LOk: Boolean;
  LT, LN: string;
begin
  if not RelayForwardDecision(ATenantAllowed,
    RelayFrameReplayable(AMethod), Int64(Length(APayload))) then
    Exit(False);
  LinkMu.Acquire;
  try
    LOk := RelayOutboxEnqueue(GLinkOutbox, AFrameId, APayload);
    LT := LinkStatTransport;
    LN := LinkStatTenant;
  finally
    LinkMu.Release;
  end;
  if not LOk then
  begin
    RelayStatsRecordShed(LT, LN);
    RelayAuditEmit(rakShed, LT, LN, 'outbox full ' + Trim(AFrameId),
      QWord(GetTickCount64));
  end;
  Result := LOk;
end;

function RelayLinkOutboxDepth: Integer;
begin
  LinkMu.Acquire;
  try
    Result := RelayOutboxDepth(GLinkOutbox);
  finally
    LinkMu.Release;
  end;
end;

{ 出队一帧（H-T3：空即 False；写成记未 ack 由调用方，写败回补由调用方）。 }
function RelayLinkDrain(out AFrameId, APayload: string): Boolean;
begin
  LinkMu.Acquire;
  try
    Result := RelayOutboxDequeue(GLinkOutbox, AFrameId, APayload);
  finally
    LinkMu.Release;
  end;
end;

procedure RelayLinkRequeueFront(const AFrameId, APayload: string);
begin
  LinkMu.Acquire;
  try
    RelayOutboxPrependFront(GLinkOutbox, AFrameId, APayload);
  finally
    LinkMu.Release;
  end;
end;

procedure RelayLinkNoteSent(const AFrameId: string);
begin
  LinkMu.Acquire;
  try
    RelayUnackedSent(GLinkUnacked, AFrameId);
  finally
    LinkMu.Release;
  end;
end;

function RelayLinkNoteAck(const AAckId: string): Boolean;
begin
  LinkMu.Acquire;
  try
    Result := RelayUnackedAck(GLinkUnacked, AAckId);
  finally
    LinkMu.Release;
  end;
end;

function RelayOutboundEnabled(const AHubUrl: string): Boolean; inline;
begin
  Result := Trim(AHubUrl) <> '';
end;

function ResolveRelayOutboundWithEnv(const AFlagUrl, AFlagTicket, AFlagTenant,
  AEnvUrl, AEnvTicket, AEnvTenant: string): TRelayLinkConfig;
begin
  { 生效值显式缺省（补刀：不依赖记录零初始化；Normalize 只收敛越界值，
    界内残留按原样生效，故此处先填缺省再归一化）。 }
  Result.Transport := '';
  Result.BackoffBaseSec := kRelayBackoffBaseSec;
  Result.BackoffMaxSec := kRelayBackoffMaxSec;
  Result.HeartbeatSec := kRelayHeartbeatSec;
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
  RelayLinkNormalizeConfig(Result);
end;

function ResolveRelayOutbound(const AFlagUrl, AFlagTicket,
  AFlagTenant: string): TRelayLinkConfig;
begin
  Result := ResolveRelayOutboundWithEnv(AFlagUrl, AFlagTicket, AFlagTenant,
    GetEnv(kRelayLinkHubUrlEnv), GetEnv(kRelayLinkHubTicketEnv),
    GetEnv(kRelayLinkTenantEnv));
  RelayLinkNormalizeConfig(Result);
end;

procedure RelayLinkNormalizeConfig(var AConfig: TRelayLinkConfig);
begin
  if (AConfig.BackoffBaseSec <= 0) or (AConfig.BackoffBaseSec > 300) then
    AConfig.BackoffBaseSec := kRelayBackoffBaseSec;
  if (AConfig.BackoffMaxSec <= 0) or (AConfig.BackoffMaxSec > 300) then
    AConfig.BackoffMaxSec := kRelayBackoffMaxSec;
  if AConfig.BackoffBaseSec > AConfig.BackoffMaxSec then
    AConfig.BackoffBaseSec := AConfig.BackoffMaxSec;
  if (AConfig.HeartbeatSec < kRelayHeartbeatMinSec) or
    (AConfig.HeartbeatSec > kRelayHeartbeatMaxSec) then
    AConfig.HeartbeatSec := kRelayHeartbeatSec;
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
begin
  { U-T3 单源：生效逻辑归 config HubTransportEffective，本函数为同层薄转调
    （签名/wire/行为零变；等价性由 TestHubTransportEffectiveSingleSource
    看守）。 }
  Result := HubTransportEffective(ATransport);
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

function RelayLinkBackoffMsFor(const AConfig: TRelayLinkConfig;
  AAttempt: Integer): Int64;
var
  C: TRelayLinkConfig;
begin
  C := AConfig;
  RelayLinkNormalizeConfig(C);
  Result := RelayReconnectDelayMsParam(AAttempt, -1,
    C.BackoffBaseSec, C.BackoffMaxSec);
end;

function RelayLinkRebuildMs(AAttempt: Integer): Int64;
begin
  Result := RelayRebuildDelayMs(AAttempt);
end;

function RelayLinkPingDue(const ALastPingMs, ANowMs: QWord): Boolean; inline;
begin
  { 单源语义：缺省 15s 与参数化一致（实现体保留内联形；等价性由
    TestRelayEffectiveValues 缺省一致断言看守）。 }
  if ANowMs < ALastPingMs then
    Exit(False);
  Result := (ANowMs - ALastPingMs) >= QWord(kRelayHeartbeatSec) * 1000;
end;

function RelayLinkPingDueFor(const AConfig: TRelayLinkConfig;
  ALastPingMs, ANowMs: QWord): Boolean;
var
  C: TRelayLinkConfig;
begin
  C := AConfig;
  RelayLinkNormalizeConfig(C);
  Result := RelayPingDueParam(ALastPingMs, ANowMs, C.HeartbeatSec);
end;

function RelayTenantAllows(const AIssuedTenant, ARouteTenant: string): Boolean; inline;
begin
  Result := (AIssuedTenant <> '') and (AIssuedTenant = ARouteTenant);
end;

{ U-T1 入站投递（读循环同路；锁外快照消费者后锁外调用；无消费者即 False；
  二进制/文本帧载荷原文交消费者；关闭帧不交（传输面已处理）。 }
function RelayLinkDeliverInbound(const AFrame: TWebSocketFrame): Boolean;
var
  LFunc: TRelayInboundFunc;
  LText: string;
begin
  Result := False;
  if not ((AFrame.Opcode = wsOpText) or (AFrame.Opcode = wsOpBinary)) then
    Exit;
  LinkMu.Acquire;
  try
    LFunc := GLinkInbound;
  finally
    LinkMu.Release;
  end;
  if not Assigned(LFunc) then
    Exit;
  LText := BytesToString(AFrame.Payload);
  try
    Result := LFunc(LText);
  except
    on E: TObject do
      Result := False;
  end;
end;

{ U-T1 入站消费者槽（声明见主 var 块 GLinkInbound；nil 即旧保活；
  只在无线程时写）。 }

procedure RelayLinkSetInboundFunc(AFunc: TRelayInboundFunc);
begin
  LinkMu.Acquire;
  try
    if GLinkHasThread then
      Exit;
    GLinkInbound := AFunc;
  finally
    LinkMu.Release;
  end;
end;

function RelayLinkEnqueueResponse(const AFrameId, APayload: string): Boolean;
var
  LOk: Boolean;
  LT, LN: string;
begin
  { 租户允许语义：配置租户空即本地聚合键（单机直连）放行，非空即自允许；
    越租拒绝发生在 hub 侧路由，本 tap 只做本端准入（与请求侧三门同形，
    唯无方法门）。响应准入恒真于租户维（空/自等价真），64KiB 为唯一拒因；
    满队 shed 仍按 (transport, tenant) 分列记。 }
  if not RelayResponseAdmitted(True, Int64(Length(APayload))) then
    Exit(False);
  LinkMu.Acquire;
  try
    LOk := RelayOutboxEnqueue(GLinkOutbox, AFrameId, APayload);
    LT := LinkStatTransport;
    LN := LinkStatTenant;
  finally
    LinkMu.Release;
  end;
  if not LOk then
  begin
    RelayStatsRecordShed(LT, LN);
    RelayAuditEmit(rakShed, LT, LN, 'outbox full ' + Trim(AFrameId),
      QWord(GetTickCount64));
  end;
  Result := LOk;
end;

procedure RelayLinkNoteAppCode(ACode: Int64; AIsCloseFrame: Boolean;
  AAccepted: Boolean; AHealthyMs: Int64);
begin
  RelayLinkNoteFirstVerdict(RelayFirstVerdictOf(ACode, AIsCloseFrame),
    AAccepted, AHealthyMs);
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
  begin
    { M14-L5-⑤ T-Funk：未知串拒绝记数（不建空桶；既有“无桶增长”语义不变）。 }
    RelayStatsRecordUnknownTransport;
    Exit;
  end;
  RelayStatsRecordShed(LEff, RelayNormalizeTenant(ATenant));
end;

{ 单次拨号会话：阻塞 Read 直到断链/被停；Ping 到期即发，不另起线程。
  返回 True=握手成功进入 Read 循环（调用方走完整退避窗），False=建连失败
  （调用方走传输重建窗；L5-④ F-T5 分流，attempt 轴统一，审计区分不变）。
  停机语义（L5 法医行）：Stop 先 Abort 本连接传输（读侧 ReadMessage 即刻
  以传输错误退出），再 wake 等待线程；cancel token 只负责建连/握手期可中断，
  不单独唤醒长持 Read（core ws 读侧只认传输关，不认 token）。
  关连接 Close 只发 close 帧不断传输（core Close 语义，见其实现注记）——读侧
  退出靠 Abort 关传输（Stop 路径）或对端 close 帧/FIN，不靠本端 Close。
  H-series 接线（单线程半双工 + 看守，W0b 结论：core 无并发 R/W 锁、
  无读超时 surface、无 Pong 可见性，故写半部同线程、驱逐靠看守
  Cancel+Abort；看守为 link 存续期唯一线程，非每重拨建）：
  入站数据/关闭帧即记活（LastActivityMs；Ping 发送不记活，无证明）；
  到期（RelayLivenessShouldReap，生测缝节拍）帧边界与看守双拆环；
  verdict 分类走 `RelayLinkNoteFirstVerdict` 缝（关闭帧→正常关，
  异常→网络错，数据帧→接受；应用层 -32000 待帧消费者调缝）；
  复位只在接受证明 + 健康达标时（kRelayHealthyResetMs）。
  返回 True=握手成功进入 Read 循环（调用方走完整退避窗），False=建连失败
  （调用方走传输重建窗；L5-④ F-T5 分流，attempt 轴统一，审计区分不变）。 }
function RelayLinkDialOnce: Boolean;
var
  LOpt: TWebSocketOptions;
  LSock: IWebSocket;
  LFrame: TWebSocketFrame;
  LLastPingMs, LNowMs, LLastActivityMs, LDialOkMs: QWord;
  LEmpty: TBytes;
  LDialStartMs, LDialElapsedMs: Int64;
  LStatTransport, LStatTenant: string;
  LCursor: string;
  LDataFrames: Integer;
  LCloseEnded: Boolean;
  LBeatSec: Int64;
  LPendId, LPendPayload: string;
  LHasPend: Boolean;
  LStopped: Boolean;
  LEffHeartbeat: Int64;
begin
  Result := False;
  LOpt := TWebSocketOptions.Default;
  LStopped := False;
  { 建连 token（H-T2 单轮语义：会话全程持有 GLinkCancel 本体，
    Stop/看守 Cancel 的正是本 token（waitable 唤醒 parked 读）；
    挂载时在 LinkMu 内按 IsCanceled 换新——Proc 的换新在退避睡眠之前，
    看守在睡眠窗内到期仍 Cancel 新 token（睡眠窗毒化），挂载时换新是
    唯一关口，stale-cancel 永不到 ConnectWebSocket；DialOnce 内持有
    期间不换新，否则 Stop/看守将 Cancel 错对象（挂死取证：join 永候）；
    已停则直接返回不建连（Stop 快照不漏新 sock）。 }
  LinkMu.Acquire;
  try
    if (GLinkStop <> nil) and GLinkStop.IsSet then
      LStopped := True
    else
    begin
      if (GLinkCancel = nil) or GLinkCancel.IsCanceled then
        GLinkCancel := NewHttpCancelToken;
      if GLinkCancel <> nil then
        LOpt := LOpt.WithCancelToken(GLinkCancel);
    end;
  finally
    LinkMu.Release;
  end;
  if LStopped then
    Exit;
  if RelayDialBearerValue(GLinkCfg.Ticket) <> '' then
    LOpt := LOpt.WithHeader(kRelayLinkAuthHeader,
      RelayDialBearerValue(GLinkCfg.Ticket));
  if RelayDialTenantValue(GLinkCfg.Tenant) <> '' then
    LOpt := LOpt.WithHeader(kRelayLinkTenantHeader,
      RelayDialTenantValue(GLinkCfg.Tenant));
  LCursor := RelayCursorHeaderValue(GLinkCursor);
  if LCursor <> '' then
    LOpt := LOpt.WithHeader(kRelayCursorHeader, LCursor);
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
  { 关停竞合收敛（补刀）：赋值后若已停，本线程自行关连接清位后返回 False，
    不依赖 Stop 快照时序（Stop 的 Abort 可能早于本次赋值，快照套接字已旧；
    此处自检后 Stop 的 join 必可收回，无挂死窗口）。 }
  if LinkStopped then
  begin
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
    Exit(False);
  end;
  { 握手成功：进入 Read 循环的轮走完整退避窗（调用方分支依据）。 }
  Result := True;
  LEffHeartbeat := GLinkCfg.HeartbeatSec;
  { 生测缝回填（H-T2b 定时器纯洁性：Start 时 seams 可能早于测试缝置位——
    归一化只认合法测试值，后置位经此回填落地到已存配置；非法值不回填。
    缝函数无覆盖时恒返配置值，与 LEffHeartbeat 相等，回填自为无操作——
    生产算子 heartbeat（如 5s）永不被常量 15s 覆盖；THR/轮询/退避
    数值零触碰）。 }
  if (LinkEffHeartbeatSec >= kRelayHeartbeatMinSec) and
    (LinkEffHeartbeatSec <= kRelayHeartbeatMaxSec) and
    (LinkEffHeartbeatSec <> LEffHeartbeat) then
    LEffHeartbeat := LinkEffHeartbeatSec;
  try
    LLastPingMs := QWord(GetTickCount64);
    LLastActivityMs := LLastPingMs;
    LDialOkMs := LLastPingMs;
    LDataFrames := 0;
    LCloseEnded := False;
    LHasPend := False;
    LBeatSec := LEffHeartbeat;
    LinkNoteActivity;
    SetLength(LEmpty, 0);
    while (not LinkStopped) and LSock.IsOpen do
    begin
      if RelayLivenessShouldReap(LinkActivityMs, QWord(GetTickCount64),
        LBeatSec) then
      begin
        LinkMu.Acquire;
        try
          GLinkReaped := True;
        finally
          LinkMu.Release;
        end;
        RelayStatsRecordReconnect(LStatTransport, LStatTenant);
        RelayAuditEmit(rakReconnect, LStatTransport, LStatTenant,
          'liveness reap', QWord(GetTickCount64));
        try
          LSock.Abort;
        except
          on E: TObject do
            ;
        end;
        Break;
      end;
      { 半双工写半部（H-T3：先排后读；空队零成本；写败回补前端后拆环）。 }
      if RelayLinkDrain(LPendId, LPendPayload) then
      begin
        LHasPend := True;
        try
          LSock.WriteText(LPendPayload);
        except
          on E: TObject do
          begin
            RelayLinkRequeueFront(LPendId, LPendPayload);
            LHasPend := False;
            Break;
          end;
        end;
        RelayLinkNoteSent(LPendId);
        LHasPend := False;
        Continue;
      end;
      try
        { U-T1 入站缝：消费者在场即交帧（锁外调用，不持 LinkMu 入消费者；
          消费真假均记活 + 帧计数（接受证明）；无消费者即旧保活行为；
          读边界即驱逐边界保持，看守 Abort 同路）。 }
        LFrame := LSock.ReadMessage;
        if LFrame.Opcode = wsOpClose then
        begin
          LCloseEnded := True;
          LLastActivityMs := QWord(GetTickCount64);
          LinkNoteActivity;
          Break;
        end;
        RelayLinkDeliverInbound(LFrame);
        Inc(LDataFrames);
        LLastActivityMs := QWord(GetTickCount64);
        LinkNoteActivity;
      except
        on E: TObject do
          Break;
      end;
      LNowMs := QWord(GetTickCount64);
      { 空闲驱逐窗内有心跳即续命：生效心跳一 Ping，窗语义见纯面门测。 }
      if RelayPingDueParam(LLastPingMs, LNowMs, LEffHeartbeat) then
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
    { 会话尾帧分类（H-T1/H-T5：直调 verdict 缝；看守已拆记过的不重复记；
      接受证明 + 健康达标才闩，Proc 消费后复位退避；纯网络错轮（零帧异常）
      记一次传输事实，分类已记 disconnect/reconnect 的轮不再重复）。 }
    if not LinkStopped then
    begin
      if LinkConsumeReaped then
        { 看守已记 'liveness reap'，本轮不再记。 }
      else if LCloseEnded and (LDataFrames = 0) then
        RelayLinkNoteFirstVerdict(rfvCleanClose, False, 0)
      else if LDataFrames > 0 then
        RelayLinkNoteFirstVerdict(RelayFirstVerdictOf(0, False), True,
          Int64(QWord(GetTickCount64)) - Int64(LDialOkMs))
      else
      begin
        RelayLinkNoteFirstVerdict(rfvNetworkError, False, 0);
        RelayAuditEmit(rakDisconnect, LStatTransport, LStatTenant,
          'peer closed', QWord(GetTickCount64));
      end;
    end;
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
  LHealthy: Boolean;
  LDialed: Boolean;
begin
  Result := nil;
  LAttempt := 0;
  repeat
    if LinkStopped then
      Break;
    LDialed := RelayLinkDialOnce;
    if LinkStopped then
      Break;
    { 毒化 token 睡前换新（H-T2：看守 reap/Stop 唤醒依赖 Cancel 本体，
      Cancel 一经触发永久毒化；睡前换新为辅——睡眠窗内看守仍可再毒化，
      真正关口在 DialOnce 挂载时按 IsCanceled 换新；Stop 后无下一轮，
      换新无害）。 }
    LinkMu.Acquire;
    try
      LHealthy := GLinkHealthy;
      GLinkHealthy := False;
      if (GLinkCancel = nil) or GLinkCancel.IsCanceled then
        GLinkCancel := NewHttpCancelToken;
    finally
      LinkMu.Release;
    end;
    if LHealthy then
      LAttempt := 0;
    { L5-④ F-T5 分流：健康轮复位后按 attempt 轴取窗——握手成功后断走完整
      退避窗（BackoffMsFor 生效值），建连失败走传输重建窗；审计 detail
      区分（'backoff round' vs 'dial fail' 已在 DialOnce 内记），零新统计键。 }
    if LDialed then
      LWaitMs := RelayLinkBackoffMsFor(GLinkCfg, LAttempt)
    else
      LWaitMs := RelayLinkRebuildMs(LAttempt);
    Inc(LAttempt);
    LinkMu.Acquire;
    try
      Inc(GLinkAttempts);
    finally
      LinkMu.Release;
    end;
    { §5a 重连次数按（transport, tenant）分列记（与 attempts 同步，
      握手失败轮亦记：重拨等待即重连意图）。 }
    { 常驻护栏（补刀）：记账（统计/审计）异常不得打死常驻线程——link 名存实亡
      且 Running 仍真是最坏形态；记账失败本轮跳过等待照睡，下一轮继续。 }
    try
      RelayStatsRecordReconnect(LinkStatTransport, LinkStatTenant);
      RelayAuditEmit(rakReconnect, LinkStatTransport, LinkStatTenant,
        'backoff round', QWord(GetTickCount64));
    except
      on E: TObject do
        ;
    end;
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
    { 生效值落定：调用方传零值/越界即走缺省（局部 record 未初始化整数位
      亦收敛，不依赖调用方清零）。 }
    RelayLinkNormalizeConfig(GLinkCfg);
    GLinkStop := Event(True);
    GLinkCancel := NewHttpCancelToken;
    GLinkAttempts := 0;
    GLinkDials := 0;
    GLinkSock := nil;
    GLinkHealthy := False;
    GLinkReaped := False;
    GLinkWatchBeats := 0;
    GLinkActivityMs := QWord(GetTickCount64);
    SetLength(GLinkOutbox.Items, 0);
    GLinkOutbox.ShedRefused := 0;
    SetLength(GLinkUnacked.Ids, 0);
    GLinkUnacked.ShedOldest := 0;
    if platform_thread_create(GLinkThread, @RelayLinkProc, nil) <> 0 then
    begin
      GLinkStop := nil;
      GLinkCancel := nil;
      Exit;
    end;
    GLinkHasThread := True;
    { 看守与主线程同存续期（非每重拨建；失败即单线程退化，行为仍旧）。 }
    if platform_thread_create(GLinkWatch, @RelayLinkWatchProc, nil) <> 0 then
    begin
      GLinkHasWatch := False;
    end
    else
      GLinkHasWatch := True;
  finally
    LinkMu.Release;
  end;
end;

procedure RelayLinkStop;
var
  LHas: Boolean;
  LThread: TPlatformThreadHandle;
  LWatch: TPlatformThreadHandle;
  LHasWatch: Boolean;
  LSock: IWebSocket;
  LDummy: Pointer;
begin
  LinkMu.Acquire;
  try
    LHas := GLinkHasThread;
    LThread := GLinkThread;
    LWatch := GLinkWatch;
    LHasWatch := GLinkHasWatch;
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
  { 先 Cancel 建连 token（waitable 唤醒管即醒 parked 读；Abort 关 fd
    唤不醒 parked poll，只拆传输），再 Abort 本连接传输，再 join 等待线程。
    顺序关键：Close 只发 close 帧不断传输（core 语义），长持 Read 的线程
    永不退出（L5 tcp 回环实测挂死取证；join 无超时会卡死 daemon 关停）。
    Cancel 唤醒 parked ReadMessage（waitable token，~10ms），Abort 拆底层
    TCP（帧间隙/未 park 路径亦断；core worktree 反哺 cde9d75 相关语义，
    本仓回环探针：Cancel 即醒，Abort 仅拆传输）。 }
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
    if LHasWatch then
      platform_thread_join(LWatch, LDummy);
    LinkMu.Acquire;
    try
      GLinkHasThread := False;
      GLinkHasWatch := False;
      GLinkSock := nil;
      GLinkCancel := nil;
      GLinkStop := nil;
      GLinkHeartbeatOverride := 0;
      { U-T1：消费者槽随存续期释放（与 GLinkCfg 同命；Stop 后重 Start 需重注，
        旧函数值不跨存续期，避免野回调）。 }
      GLinkInbound := nil;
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
