unit code888.provider.http;
{**
 * 生产出站：ILLMTransport ← core IHttpTransport（D18）。
 * 只 uses http.base/intf/headers/message — 不拉 full nextpas.core.http（避 TLS 编译链）。
 * 真 H1 transport 可注入；门测 TCannedCoreHttpTransport。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.http.base,
  nextpas.core.http.intf,
  nextpas.core.http.headers,
  nextpas.core.http.message,
  nextpas.core.io.intf,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.provider.transport;

type
  THttpLLMTransport = class(TInterfacedObject, ILLMTransport, ILLMStreamTransport)
  private
    FCore: IHttpTransport;
    FLastCoreUrl: string;
    FLastMethod: string;
    FLastTimeoutMs: Int64;
    FLastIdleMs: Int64;
  public
    constructor Create(const ACore: IHttpTransport);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    function OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
      out ABody: IReader; out AErr: string): Boolean;
    property Core: IHttpTransport read FCore;
    property LastCoreUrl: string read FLastCoreUrl;
    property LastMethod: string read FLastMethod;
    { 最近一次 OpenSSE 的超时落值（透传可观测；读侧门测读回验证） }
    property LastTimeoutMs: Int64 read FLastTimeoutMs;
    property LastIdleMs: Int64 read FLastIdleMs;
  end;

{ SSE 桥探测面（K3.2 背压峰值可观测）：装饰读侧（TSSEErrorReader）实现本接口，
  门测经 QI 观测在途高水位有界；实现体仍在 implementation（桥内部不外泄）。
  P0 feeder 收束：settled/pending 计数经本接口可观测（PendingBytes/HasPending/
  IsSettledEmpty/IsDone 与 Peak 同锁，零拷贝只读）。 }
type
  ISSEBridge = interface
    ['{E7B21C40-9D3F-4A6B-8C1D-5F0A9B2C4D6E}']
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function PeakPendingBytes: SizeUInt;
    function PendingBytes: SizeUInt;
    function HasPendingData: Boolean;
    function IsSettledEmpty: Boolean;
    function IsDone: Boolean;
    { P0 可 join 持有收割口（K65 AV 根因修复后转正为公开缝：认领语义——首个
      调用者独占收割，成功摘槽 / 超时 detach 摘槽二选一；feeder 退出侧跳过） }
    function JoinFeeder(ATimeoutMs: Integer): Boolean;
  end;

{ 保活证明：当前存活桥计数（Create+1/Destroy-1；读侧持有期间不归零） }
function SSEBridgeLiveCount: Integer;
{ feeder 句柄池在途计数（create+1/join-1；可 join 池持有，线程归零可观测） }
function SSEFeederLiveCount: Integer;

{ T2 feeder 有界（目标 8）：在飞 feeder 上限与具名 shed。
  默认 64（C9 TIER_B 档 turn 上限 128 的一半；feeder 与 turn 1:1 配对，64 即
  允许半数 turn 同时在建流；turn 池 8 的慢路径下 feeder 排空更快，不卡门）。
  0 = 不限（兜底逃生，供门测对照与紧急放行；生产缺省恒有界）。
  满时 OpenSSE 不建流、不占位，返具名错（fail-closed 可重试，-32016 同族）。 }
const
  kFeederDefaultMaxWorkers = 64;

function FeederMaxWorkers: Integer;
function FeederLivePeak: Integer;
procedure SetFeederMaxWorkers(AMax: Integer);
{ P2-129 传输文面单源（OpenSSE 无传输/忙碌/落子失败三腿 + RoundTrip 无传输一腿
  共四处手写，改词须四改；此处叶常量唯一文本环 + 纯函数，四腿同词消费，
  门测同词钉住）。 }
function HttpNoTransportText: string; inline;
function HttpFeederBusyText: string; inline;
function HttpFeederSpawnFailedText: string; inline;
{ P2-130 等待文面单源（WaitForHeaders 取消/头缺失双腿 + feeder 空响应/整包空响应
  双腿共四处手写，改词须四改；此处叶常量唯一文本环 + 纯函数，四腿同词消费，
  门测同词钉住）。 }
function HttpCancelledText: string; inline;
function HttpHeadersNotReceivedText: string; inline;
function HttpNilResponseText: string; inline;
{ P2-131 空闲超时文面单源（TryFireIdleTimeout + WaitForHeaders 无头等待
  双腿共两处手写，改词须两改；此处叶常量前后缀唯一文本环 + 纯函数，
  双腿同词消费，门测同词钉住）。 }
function HttpIdleTimeoutText(AIdleMs: Integer): string;
{ P2-132 兜底拷贝文面单源（FallbackCopy ECore/ENextPasError 双腿 +
  异类 foreign 一腿共三处手写，改词须三改；此处叶常量双前缀唯一文本环 +
  纯函数，三腿同词消费，门测同词钉住）。 }
function HttpFallbackCopyText(const AErr: string): string; inline;
function HttpFallbackCopyForeignText(const AErr: string): string; inline;
{ P2-133 通用传输错误单源（feeder ECore/ENextPasError 双腿 + 异类 foreign
  一腿 + RoundTrip 整包 ECore/ENextPasError 双腿共五处手写，改词须五改；
  此处叶常量双前缀唯一文本环 + 纯函数，五腿同词消费，门测同词钉住）。 }
function HttpTransportErrorText(const AErr: string): string; inline;
function HttpTransportErrorForeignText(const AErr: string): string; inline;

type
  TCannedCoreHttpTransport = class(TInterfacedObject, IHttpTransport)
  private
    FStatus: THttpStatus;
    FBody: string;
    FLastMethod: string;
    FLastUrl: string;
    FLastBodyLen: Integer;
    FLastAuth: string;
    FHdrName: string;   { K74：可选注入响应头（Retry-After 门测用） }
    FHdrValue: string;
  public
    constructor Create(AStatus: THttpStatus; const ABody: string);
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
    { K74：注入单个响应头（如 retry-after）；空名 = 不注入 }
    procedure SetRetryHeader(const AName, AValue: string);
    property LastMethod: string read FLastMethod;
    property LastUrl: string read FLastUrl;
    property LastBodyLen: Integer read FLastBodyLen;
    property LastAuth: string read FLastAuth;
  end;

implementation

uses
  code888.version,
  code888.shared.tokens,
  nextpas.core.errors,
  nextpas.core.exception,
  nextpas.core.io.pipe,
  nextpas.core.sync,
  nextpas.core.time,
  nextpas.core.platform.thread;

const
  kSSEErrBodyCap = CODE888_SSE_ERR_BODY_CAP;   { K74：非 200 错误体累积上限；单源 version }
  { kSSEErrSettleMs/kSSEWaitGranMs 单源 shared.tokens（本单元不复刻常量，防漂移） }

  { P2-129 传输叶常量唯一文本环（无传输/忙碌/落子失败三裸形；
    OpenSSE 三腿 + RoundTrip 无传输一腿同词消费，门测同词钉住）。 }
  kHttpNoTransportText = 'http transport: no IHttpTransport';
  kHttpFeederBusyText = 'http transport: feeder busy, retryable';
  kHttpFeederSpawnFailedText = 'http transport: sse feeder spawn failed';
  { P2-130 等待叶常量唯一文本环（取消/头缺失/空响应三裸形；
    WaitForHeaders 双腿 + 空响应双腿同词消费，门测同词钉住）。 }
  kHttpCancelledText = 'http transport: cancelled';
  kHttpHeadersNotReceivedText = 'http transport: sse headers not received';
  kHttpNilResponseText = 'http transport: nil response';
  { P2-131 空闲超时叶常量唯一文本环（前后缀双件；
    TryFireIdleTimeout + WaitForHeaders 无头等待双腿同词消费，
    门测同词钉住）。 }
  kHttpIdleTimeoutPrefix = 'http transport error: sse idle timeout (no chunk for ';
  kHttpIdleTimeoutSuffix = ' ms)';
  { P2-132 兜底拷贝叶常量唯一文本环（双前缀；
    FallbackCopy 双腿 + 异类 foreign 一腿同词消费，门测同词钉住）。 }
  kHttpFallbackCopyPrefix = 'http transport error: fallback copy: ';
  kHttpFallbackCopyForeignPrefix = 'http transport error: fallback copy foreign: ';
  { P2-133 通用传输错误叶常量唯一文本环（双前缀；
    feeder 双腿 + 异类 foreign 一腿 + 整包双腿同词消费，门测同词钉住）。 }
  kHttpTransportErrorPrefix = 'http transport error: ';
  kHttpTransportErrorForeignPrefix = 'http transport error: foreign: ';

{ P2-129 传输文面纯函数（叶常量唯一文本环） }
function HttpNoTransportText: string; inline;
begin
  Result := kHttpNoTransportText;
end;

function HttpFeederBusyText: string; inline;
begin
  Result := kHttpFeederBusyText;
end;

function HttpFeederSpawnFailedText: string; inline;
begin
  Result := kHttpFeederSpawnFailedText;
end;

{ P2-130 等待文面纯函数（叶常量唯一文本环） }
function HttpCancelledText: string; inline;
begin
  Result := kHttpCancelledText;
end;

function HttpHeadersNotReceivedText: string; inline;
begin
  Result := kHttpHeadersNotReceivedText;
end;

function HttpNilResponseText: string; inline;
begin
  Result := kHttpNilResponseText;
end;

{ P2-131 空闲超时文面纯函数（叶常量唯一文本环；带数形经实现区既有
  text.conv 边，不 inline） }
function HttpIdleTimeoutText(AIdleMs: Integer): string;
begin
  Result := kHttpIdleTimeoutPrefix + IntToStr(AIdleMs) + kHttpIdleTimeoutSuffix;
end;

{ P2-132 兜底拷贝文面纯函数（叶常量唯一文本环） }
function HttpFallbackCopyText(const AErr: string): string; inline;
begin
  Result := kHttpFallbackCopyPrefix + AErr;
end;

function HttpFallbackCopyForeignText(const AErr: string): string; inline;
begin
  Result := kHttpFallbackCopyForeignPrefix + AErr;
end;

{ P2-133 通用传输错误纯函数（叶常量唯一文本环） }
function HttpTransportErrorText(const AErr: string): string; inline;
begin
  Result := kHttpTransportErrorPrefix + AErr;
end;

function HttpTransportErrorForeignText(const AErr: string): string; inline;
begin
  Result := kHttpTransportErrorForeignPrefix + AErr;
end;

{ ── K65 活流出站 v2 ──────────────────────────────────────────────────
  core 客户端的活流原语是 RoundTrip 阻塞期间的推回调（ResponseBodyChunk /
  ResponseStatus，同步派发在调用方线程）；v1 直接交 NewBodyReader 快照 =
  全量缓冲伪活流（真 H1 面 delta 全部滞后到整流收完）。现以 sink→有界管道
  + feeder 线程跑 RoundTrip 把推模型适配成拉式 IReader：响应头到达即放行
  读侧，body 渐进可读。选项无视面（canned/fake transport）走快照兜底拷贝，
  语义与缓冲路径等价。
  锚三家：codex / grok-build eventsource_stream 字节增量、opencode chunk
  消费；差异=进程内管道适配 core 推模型，H1 客户端 pull 化列 core 反哺候选 }
type
  { SSE 桥持有：OpenSSE 经装饰读侧持有桥引用（方法调用即 use，
    引用计数保活跨线程交接与提前退出，无需额外持有变量）。
    接口声明见 interface 段 ISSEBridge（K3.2 探测面）；此处直接引用。 }

  { SSE 桥：feeder 线程与读侧的握手点 + 块 sink。
    所有回调都在 feeder 线程（RoundTrip 同步派发）→ 状态字段单写者；
    读侧仅经 WaitForHeaders 握手后读取。ChunkSink 跨 llhttp cdecl 边界，
    绝不抛出 }
  TSSEBridge = class(TInterfacedObject, ISSEBridge)
  private
    FWriter: IPipeWriter;
    FMu: INativeMutex;
    FCond: ICondVar;
    FStatus: Integer;
    FHasStatus: Boolean;
    FDone: Boolean;
    FErrMsg: string;
    FSawChunk: Boolean;
    FRetryAfterMs: Int64;   { K74：响应头 Retry-After 解析值（<0 = 无） }
    FGrokHint: Integer;     { GW-T1：x-should-retry 解析值（1/0/-1缺席；缺席沿状态语义） }
    FCancelToken: IHttpCancelToken;
    FLastActivityMs: UInt64; { idle 事件：最近块/头/建桥时刻 }
    FIdleLimitMs: Int64;     { idle 事件：超此毫秒无活动即终端错误 }
    FPending: SizeUInt; { 在途字节（写-读差）：读侧事件等待谓词 }
    FPeakPending: SizeUInt; { K3.2：在途高水位（背压上限可观测；只增不减，锁内维护） }
    FFeederHandle: TPlatformThreadHandle; { P0 可 join 句柄池持有：桥持单槽，池计全局 }
    FFeederJoined: Boolean;
  public
    constructor Create(const AWriter: IPipeWriter; AIdleLimitMs: Int64);
    destructor Destroy; override;
    procedure SetCancelToken(const AToken: IHttpCancelToken);
    procedure CancelTransport;
    procedure ChunkSink(const AData: PByte; ASize: SizeUInt);
    procedure StatusSink(const AStatus: THttpStatus);
    procedure SetStatusIfAbsent(AStatus: Integer);
    procedure FallbackCopy(const R: IReader);
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    { K69：头后终端错误探测——FDone 且带错误消息（读侧见 EOF 时询问；
      干净收束 Finish('') → False）。与 FErrMsg 同锁，先于写端封口置位 }
    function TerminalError(out AMsg: string): Boolean;
    { K74→单入口：feeder 收束前捕获响应头 Retry-After 解析值（RoundTrip
      返回后头已定；经 transport 头重载单调，不再双调 Value） }
    procedure CaptureResponseMeta(const AHeaders: IHttpHeaders);
    { idle 事件：原子判定+取因（不封口；调用方 Finish 幂等收尾）。
      读侧/头等待谁先 Finish 谁定因：idle 先封口再 Cancel，
      feeder 后续 Finish 为空操作，终端因恒为 idle。 }
    function TryFireIdleTimeout(out AMsg: string): Boolean;
    { 共享 idle 检查：到期则 Finish+Cancel 并返 True（事件驱动，无看门狗） }
    function FireIdleIfExpired: Boolean;
    procedure NoteBytesRead(ACount: SizeUInt);
    function HasPendingData: Boolean;
    function IsSettledEmpty: Boolean;
    function IdleRemainingMs: Int64;
    procedure WaitForProgress(ATimeoutNs: Int64);
    function IsDone: Boolean;
    { K3.2：在途高水位只读观测（背压上限可测；正常活流 ≤ 管道 4KiB + 单块 4KiB + 头余量） }
    function PeakPendingBytes: SizeUInt;
    { P0 背压计数可观测：当前在途字节（PendingBytes）与 settled/pending 判定同锁 }
    function PendingBytes: SizeUInt;
    { K74：限时等 feeder 收束（Finish 广播）——True=已收束（头/元数据确定），
      False=超时（降级为无提示，语义同 K70） }
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function RetryAfterMs: Int64;
    { GW-T1：x-should-retry 解析值只读观测（1/0/-1缺席；与 RetryAfterMs 同锁） }
    function GrokHint: Integer;
    { P0 feeder 句柄池：建流后主线程登记，失败/收敛路径限时 join，feeder 退出自清 }
    procedure SetFeederHandle(const H: TPlatformThreadHandle);
    procedure ClearFeederOnExit;
    function JoinFeeder(ATimeoutMs: Integer): Boolean;
    property SawChunk: Boolean read FSawChunk;
  end;

var
  GSEELiveBridges: Integer;
  GSEELiveMu: INativeMutex;
  GFeederMu: INativeMutex;
  GFeederHandles: array of TPlatformThreadHandle;
  GFeederLive: Integer;
  GFeederPeak: Integer;
  GFeederMaxWorkers: Integer = kFeederDefaultMaxWorkers;

{ 保活证明：当前存活桥计数（Create+1/Destroy-1；读侧持有期间不归零） }
function SSEBridgeLiveCount: Integer;
begin
  if GSEELiveMu = nil then
    Exit(0);
  GSEELiveMu.Acquire;
  try
    Result := GSEELiveBridges;
  finally
    GSEELiveMu.Release;
  end;
end;

{ feeder 句柄池：可 join 持有（替代 detach），线程归零可观测；接口引用零拷贝 }
function SSEFeederLiveCount: Integer;
begin
  if GFeederMu = nil then
    Exit(0);
  GFeederMu.Acquire;
  try
    Result := GFeederLive;
  finally
    GFeederMu.Release;
  end;
end;

procedure FeederPoolAdd(const H: TPlatformThreadHandle);
var
  N: Integer;
begin
  if (H = nil) or (GFeederMu = nil) then
    Exit;
  GFeederMu.Acquire;
  try
    N := Length(GFeederHandles);
    SetLength(GFeederHandles, N + 1);
    GFeederHandles[N] := H;
    { T2 计数归一：取位已 +1，此处只记句柄不重复计数（峰值在取位时已记）。 }
  finally
    GFeederMu.Release;
  end;
end;

{ T2 feeder 准入：非阻塞试取位（满即 False，不占位）。0=不限恒 True。
  取位成功即占位计数（GFeederLive+1），由 feeder 退出自清归还；
  create 失败路径由 FeederReleaseSlot 归还（bridge 侧无退出自清）。 }
function FeederTryAcquire: Boolean;
begin
  Result := True;
  if GFeederMu = nil then
    Exit;
  GFeederMu.Acquire;
  try
    if (GFeederMaxWorkers > 0) and (GFeederLive >= GFeederMaxWorkers) then
      Exit(False);
    Inc(GFeederLive);
    if GFeederLive > GFeederPeak then
      GFeederPeak := GFeederLive;
  finally
    GFeederMu.Release;
  end;
end;

{ T2 占位归还（仅 create 失败路径；feeder 正常退出走 ClearFeederOnExit 自清）。 }
procedure FeederReleaseSlot;
begin
  if GFeederMu = nil then
    Exit;
  GFeederMu.Acquire;
  try
    Dec(GFeederLive);
    if GFeederLive < 0 then
      GFeederLive := 0;
  finally
    GFeederMu.Release;
  end;
end;

function FeederMaxWorkers: Integer;
begin
  if GFeederMu = nil then
    Exit(kFeederDefaultMaxWorkers);
  GFeederMu.Acquire;
  try
    Result := GFeederMaxWorkers;
  finally
    GFeederMu.Release;
  end;
end;

function FeederLivePeak: Integer;
begin
  if GFeederMu = nil then
    Exit(0);
  GFeederMu.Acquire;
  try
    Result := GFeederPeak;
  finally
    GFeederMu.Release;
  end;
end;

procedure SetFeederMaxWorkers(AMax: Integer);
begin
  if GFeederMu = nil then
    Exit;
  GFeederMu.Acquire;
  try
    if AMax < 0 then
      AMax := 0;
    GFeederMaxWorkers := AMax;
    if (AMax > 0) and (GFeederPeak > AMax) then
      GFeederPeak := AMax;
  finally
    GFeederMu.Release;
  end;
end;

procedure FeederPoolRemove(const H: TPlatformThreadHandle);
var
  I, N: Integer;
begin
  if (H = nil) or (GFeederMu = nil) then
    Exit;
  GFeederMu.Acquire;
  try
    N := Length(GFeederHandles);
    for I := 0 to N - 1 do
      if GFeederHandles[I] = H then
      begin
        GFeederHandles[I] := GFeederHandles[N - 1];
        SetLength(GFeederHandles, N - 1);
        Dec(GFeederLive);
        if GFeederLive < 0 then
          GFeederLive := 0;
        Break;
      end;
  finally
    GFeederMu.Release;
  end;
end;

constructor TSSEBridge.Create(const AWriter: IPipeWriter; AIdleLimitMs: Int64);
begin
  inherited Create;
  FWriter := AWriter;
  FMu := Mutex;
  FCond := CondVar;
  FRetryAfterMs := -1;
  FGrokHint := -1;
  FPending := 0;
  FPeakPending := 0;
  FFeederHandle := nil;
  FFeederJoined := True;
  FLastActivityMs := GetTickCount64;
  if AIdleLimitMs > 0 then
    FIdleLimitMs := AIdleLimitMs
  else
    FIdleLimitMs := CODE888_SSE_IDLE_TIMEOUT_MS;
  if GSEELiveMu <> nil then
  begin
    GSEELiveMu.Acquire;
    try
      Inc(GSEELiveBridges);
    finally
      GSEELiveMu.Release;
    end;
  end;
end;

destructor TSSEBridge.Destroy;
begin
  if FWriter <> nil then
    FWriter.Close;   { 防呆：feeder 异常未走 Finish 时放行读侧 EOF }
  try
    JoinFeeder(kSSEErrSettleMs); { 句柄池收束：已认领/自清则即返；滞留则认领收尾（Cancel＋封写端＋二次 join，仍飞则 detach 摘槽——退出侧已跳过，无双重释放） }
  except
    on E: TObject do ;
  end;
  if GSEELiveMu <> nil then
  begin
    GSEELiveMu.Acquire;
    try
      Dec(GSEELiveBridges);
    finally
      GSEELiveMu.Release;
    end;
  end;
  inherited Destroy;
end;

procedure TSSEBridge.SetCancelToken(const AToken: IHttpCancelToken);
begin
  FMu.Acquire;
  try
    FCancelToken := AToken;
  finally
    FMu.Release;
  end;
end;

procedure TSSEBridge.CancelTransport;
var
  LTok: IHttpCancelToken;
begin
  FMu.Acquire;
  try
    LTok := FCancelToken;
  finally
    FMu.Release;
  end;
  if LTok <> nil then
    try
      LTok.Cancel;
    except
      on E: TObject do ;
    end;
end;

procedure TSSEBridge.ChunkSink(const AData: PByte; ASize: SizeUInt);
var
  LWriter: IPipeWriter;
  LOk: Boolean;
begin
  if (AData = nil) or (ASize = 0) then
    Exit;
  FMu.Acquire;
  try
    FSawChunk := True;
    FLastActivityMs := GetTickCount64;
    LWriter := FWriter;   { 接口引用续命：Finish 并发封口也不悬垂 }
  finally
    FMu.Release;
  end;
  if LWriter = nil then
    Exit;   { Finish 后到达的块：已定稿，丢弃（取消竞态同理） }
  { M4（2026-11-26 全仓审查）：pending 改为**写前预占、失败回滚**。
    旧实现先 Write（可能阻塞、读侧同时消费）后 Inc(FPending)，而读侧
    `NoteBytesRead` 按实际读量扣减并钳 0 ⇒ 理论上读侧可扣到「尚未 Inc」的
    字节，之后写侧再 Inc ⇒ pending 永久高估 ⇒ `HasPendingData` 恒真 ⇒
    读侧跳过 `FireIdleIfExpired` 进阻塞读 ⇒ idle 超时静默失效。
    **实测边界（必须记录）**：本轮门测（40 轮 canned 流 + 写读交错，含负控）
    **未能复现**该偏差——canned transport 一次性交付、写侧不会长时间阻塞在
    管道上，窗口过窄。故本改动定位为**结构性加固**：预占使 pending 恒为真实
    在途字节的**上界**（读侧永不扣到未预占的字节），`PeakPendingBytes` 语义
    随之变为「预占峰值」。它不是已复现缺陷的修复。 }
  FMu.Acquire;
  try
    Inc(FPending, ASize);
    if FPending > FPeakPending then
      FPeakPending := FPending;
    FCond.Broadcast;
  finally
    FMu.Release;
  end;
  LOk := False;
  try
    { 有界管道满则阻塞——读侧泵推进即释放；读侧已弃时写入失败即丢弃 }
    LWriter.Write(AData^, ASize);
    LOk := True;
  except
    ;   { cdecl 边界内吞异常（含读侧关闭 EIOError） }
  end;
  if not LOk then
  begin
    { 写失败：回滚预占，保持 pending 反映真实在途。 }
    FMu.Acquire;
    try
      if FPending >= ASize then
        Dec(FPending, ASize)
      else
        FPending := 0;
      FCond.Broadcast;
    finally
      FMu.Release;
    end;
  end;
end;

procedure TSSEBridge.StatusSink(const AStatus: THttpStatus);
begin
  SetStatusIfAbsent(Integer(AStatus));
end;

procedure TSSEBridge.SetStatusIfAbsent(AStatus: Integer);
begin
  FMu.Acquire;
  try
    FLastActivityMs := GetTickCount64;   { 头到达亦为进展 }
    if not FHasStatus then
    begin
      FStatus := AStatus;
      FHasStatus := True;
      FCond.Broadcast;
    end;
  finally
    FMu.Release;
  end;
end;

procedure TSSEBridge.FallbackCopy(const R: IReader);
var
  Buf: array[0..4095] of Byte;
  N: SizeUInt;
  LWriter: IPipeWriter;
begin
  if R = nil then
    Exit;
  FMu.Acquire;
  try
    LWriter := FWriter;
  finally
    FMu.Release;
  end;
  if LWriter = nil then
    Exit;
  repeat
    N := SizeUInt(R.Read(Buf[0], SizeOf(Buf)));
    if N = 0 then
      Break;
    try
      LWriter.Write(Buf[0], N);
    except
      Break; { 读侧已弃：写入失败即丢弃（零拷贝复用：栈缓冲直写） }
    end;
    FMu.Acquire;
    try
      Inc(FPending, N);
      if FPending > FPeakPending then
        FPeakPending := FPending;
      FLastActivityMs := GetTickCount64; { 兜底块亦为进展 }
      FCond.Broadcast;
    finally
      FMu.Release;
    end;
  until False;
end;

procedure TSSEBridge.Finish(const AErrMsg: string);
var
  LWriter: IPipeWriter;
begin
  LWriter := nil;
  FMu.Acquire;
  try
    if FDone then
      Exit;   { 幂等：idle 与 feeder 竞态只首个定因 }
    FErrMsg := AErrMsg;
    FDone := True;
    FCond.Broadcast;
    LWriter := FWriter;
    FWriter := nil;
  finally
    FMu.Release;
  end;
  if LWriter <> nil then
    LWriter.Close;   { 写侧封口在广播后：读侧排空即见 EOF }
end;

function TSSEBridge.TryFireIdleTimeout(out AMsg: string): Boolean;
begin
  FMu.Acquire;
  try
    Result := (not FDone) and
      (GetTickCount64 - FLastActivityMs >= UInt64(FIdleLimitMs));
    if Result then
      AMsg := HttpIdleTimeoutText(FIdleLimitMs);
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.FireIdleIfExpired: Boolean;
var
  LMsg: string;
begin
  Result := False;
  if not TryFireIdleTimeout(LMsg) then
    Exit;
  Finish(LMsg);
  CancelTransport;
  Result := True;
end;

procedure TSSEBridge.NoteBytesRead(ACount: SizeUInt);
begin
  if ACount = 0 then
    Exit;
  FMu.Acquire;
  try
    if FPending >= ACount then
      Dec(FPending, ACount)
    else
      FPending := 0;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.HasPendingData: Boolean;
begin
  FMu.Acquire;
  try
    Result := FPending > 0;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.IsSettledEmpty: Boolean;
begin
  FMu.Acquire;
  try
    Result := FDone and (FPending = 0);
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.IdleRemainingMs: Int64;
var
  LElapsed: UInt64;
begin
  FMu.Acquire;
  try
    if FDone then
      Exit(0);
    LElapsed := GetTickCount64 - FLastActivityMs;
    if LElapsed >= UInt64(FIdleLimitMs) then
      Exit(0);
    Result := FIdleLimitMs - Int64(LElapsed);
  finally
    FMu.Release;
  end;
end;

procedure TSSEBridge.WaitForProgress(ATimeoutNs: Int64);
begin
  FMu.Acquire;
  try
    FCond.WaitTimeout(FMu, ATimeoutNs);
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.IsDone: Boolean;
begin
  FMu.Acquire;
  try
    Result := FDone;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.PeakPendingBytes: SizeUInt;
begin
  FMu.Acquire;
  try
    Result := FPeakPending;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.PendingBytes: SizeUInt;
begin
  FMu.Acquire;
  try
    Result := FPending;
  finally
    FMu.Release;
  end;
end;

procedure TSSEBridge.SetFeederHandle(const H: TPlatformThreadHandle);
begin
  FMu.Acquire;
  try
    FFeederHandle := H;
    FFeederJoined := (H = nil);
  finally
    FMu.Release;
  end;
  if H <> nil then
    FeederPoolAdd(H);
end;

procedure TSSEBridge.ClearFeederOnExit;
var
  H: TPlatformThreadHandle;
begin
  FMu.Acquire;
  try
    if FFeederJoined then
      Exit;
    H := FFeederHandle;
    FFeederHandle := nil;
    FFeederJoined := True;
  finally
    FMu.Release;
  end;
  if H = nil then
    Exit;
  { feeder 退出自清：主线程未认领（无 JoinFeeder 在途/在后）时句柄唯此可释——自 detach
    回收 OS 侧资源（join 已赢则早退至此不及，自 join 死锁故唯 detach）；
    摘槽在后，计数归零可观测仍以自清为准。 }
  try
    platform_thread_detach(H);
  except
    on E: TObject do ;
  end;
  FeederPoolRemove(H);
end;

function TSSEBridge.JoinFeeder(ATimeoutMs: Integer): Boolean;
var
  H: TPlatformThreadHandle;
  LRet: Pointer;
  RC: Int32;
  LWriter: IPipeWriter;
begin
  FMu.Acquire;
  try
    if FFeederJoined or (FFeederHandle = nil) then
      Exit(True);
    { P0 认领（K65 AV 根因修复）：此调用独占收割权——成功摘槽 / 放弃 detach
      摘槽二选一；feeder 退出侧（ClearFeederOnExit）见 FFeederJoined 即跳过。
      旧代码锁外 timedjoin 与退出侧 detach＋Dispose 并发触同一句柄 →
      use-after-free 堆腐蚀，崩在毫不相关的后续 thread_create（实测 K65
      feeder 线程 AV）。认领后两条路互斥，堆句柄恰好释放一次。 }
    H := FFeederHandle;
    FFeederHandle := nil;
    FFeederJoined := True;
  finally
    FMu.Release;
  end;
  LRet := nil;
  RC := -1;
  try
    RC := platform_thread_timedjoin(H, ATimeoutMs, LRet);
  except
    on E: TObject do
      RC := -1;
  end;
  if RC = 0 then
  begin
    { 独占收割：退出侧已跳过，此处必摘槽（旧 `if not FFeederJoined` 在认领语义
      下恒假——不摘即漏槽，旧超时留槽分支的计数黑洞一并关闭）。 }
    FeederPoolRemove(H);
    Result := True;
    Exit;
  end;
  { P0 超时认领收尾：仍在飞（RC=1）先 Cancel 放行网络阻塞并强制关闭写端
    （后续 ChunkSink 丢弃，防悬空写），再同预算二次 timedjoin 确认；仍未收束
    则 detach 摘槽返 False（运行中 detach 合法；退出侧见已认领即跳过，
    无双重释放）。非法句柄（RC 非 0/1）同路 detach 摘槽——认领下无他者触
    句柄，池计数恒配平（见 FeederTryAcquire）。 }
  if RC = 1 then
  begin
    try
      CancelTransport;
    except
      on E: TObject do ;
    end;
    LWriter := nil;
    FMu.Acquire;
    try
      LWriter := FWriter;
      FWriter := nil;
    finally
      FMu.Release;
    end;
    if LWriter <> nil then
      try
        LWriter.Close;
      except
        on E: TObject do ;
      end;
    LRet := nil;
    try
      RC := platform_thread_timedjoin(H, ATimeoutMs, LRet);
    except
      on E: TObject do
        RC := -1;
    end;
    if RC = 0 then
    begin
      FeederPoolRemove(H);
      Result := True;
      Exit;
    end;
  end;
  try
    platform_thread_detach(H);
  except
    on E: TObject do ;
  end;
  FeederPoolRemove(H);
  Result := False;
end;

function TSSEBridge.WaitForHeaders(out AStatus: Integer;
  out AErrMsg: string): Boolean;
var
  LWaitedMs: Int64;
  LMsg: string;
  LExpired: Boolean;
  LCancelled: Boolean;
  LWriter: IPipeWriter;
begin
  Result := False;
  AStatus := 0;
  AErrMsg := '';
  LWriter := nil;
  FMu.Acquire;
  try
    LWaitedMs := 0;
    while (not FHasStatus) and (not FDone) do
    begin
      LCancelled := (FCancelToken <> nil) and FCancelToken.IsCanceled;
      if LCancelled then
      begin
        AErrMsg := HttpCancelledText;
        Break;
      end;
      if not FCond.WaitTimeout(FMu, Int64(kSSEWaitGranMs) * 1000000) then
      begin
        Inc(LWaitedMs, kSSEWaitGranMs);
        { 共享 idle 检查：无头等待亦受 idle 预算（事件唤醒，无看门狗线程） }
        LExpired := (not FDone) and
          (GetTickCount64 - FLastActivityMs >= UInt64(FIdleLimitMs));
        if LExpired then
        begin
          LMsg := HttpIdleTimeoutText(FIdleLimitMs);
          FErrMsg := LMsg;
          FDone := True;
          FCond.Broadcast;
          LWriter := FWriter;
          FWriter := nil;
        end;
        if LWaitedMs >= kSSEErrSettleMs then   { 头等待硬上限收束契约：超 5s 即返，交调用方排空+WaitSettled+JoinFeeder 确定性收束；防 120s 资源滞留 }
          Break;
      end;
    end;
    if FHasStatus then
    begin
      AStatus := FStatus;
      Result := True;
    end
    else
    begin
      { idle 触发已在锁内置因（幂等：feeder 后续 Finish 为空操作） }
      if FDone and (FErrMsg <> '') then
        AErrMsg := FErrMsg
      else if AErrMsg = '' then
      begin
        AErrMsg := FErrMsg;
        if AErrMsg = '' then
          AErrMsg := HttpHeadersNotReceivedText;
      end;
      if (LWriter = nil) and FDone then
      begin
        LWriter := FWriter;
        FWriter := nil;
      end;
    end;
  finally
    FMu.Release;
  end;
  if LWriter <> nil then
    LWriter.Close; { 封口放行读侧；feeder 后续 Finish 为空操作 }
  { 锁外取消在飞 RoundTrip（锁内已定因，避免搬运死锁）：头失败/超时即 Cancel，
    放行网络阻塞 feeder，防管道与线程滞留；成功不取消，幂等无害 }
  if not Result then
    CancelTransport;
end;

{ K69：FDone 且带错误消息 = 头后传输中断（Finish 置消息先于封口，
  读侧见 EOF 时此值已定） }
function TSSEBridge.TerminalError(out AMsg: string): Boolean;
begin
  FMu.Acquire;
  try
    Result := FDone and (FErrMsg <> '');
    AMsg := FErrMsg;
  finally
    FMu.Release;
  end;
end;

{ K74→单入口：feeder 在 RoundTrip 返回后调用——响应头此时已定。
  经 transport 头重载单调（秒/ms/date 全链），无头/解析失败保持 -1 不臆造；
  GW-T1：同点捕获 x-should-retry（经 ParseGrokShouldRetryHint 单源，
  缺席 -1，不臆造；与 RetryAfterMs 同锁，泵经 ISSEGrokHint 消费）。 }
procedure TSSEBridge.CaptureResponseMeta(const AHeaders: IHttpHeaders);
var
  R: Int64;
  G: Integer;
begin
  R := ParseRetryAfterMs(AHeaders);
  G := ParseGrokShouldRetryHint(AHeaders);
  FMu.Acquire;
  try
    if R >= 0 then
      FRetryAfterMs := R;
    FGrokHint := G;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.WaitSettled(ATimeoutMs: Integer): Boolean;
var
  LWaited: Integer;
begin
  FMu.Acquire;
  try
    LWaited := 0;
    while not FDone do
    begin
      if not FCond.WaitTimeout(FMu, Int64(kSSEWaitGranMs) * 1000000) then
      begin
        Inc(LWaited);
        if LWaited * kSSEWaitGranMs >= ATimeoutMs then
          Break;
      end;
    end;
    Result := FDone;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.RetryAfterMs: Int64;
begin
  FMu.Acquire;
  try
    Result := FRetryAfterMs;
  finally
    FMu.Release;
  end;
end;

{ GW-T1：x-should-retry 解析值只读观测（1/0/-1缺席；缺席沿状态语义） }
function TSSEBridge.GrokHint: Integer;
begin
  FMu.Acquire;
  try
    Result := FGrokHint;
  finally
    FMu.Release;
  end;
end;

{ K69：读侧装饰器——Read 直通管道；携带桥引用（保活 + 终端错误探测面）。
  泵 QueryInterface ISSEErrorAware 探测能力，无装饰 = 干净 EOF 语义。
  K74：同对象实现 ISSERetryHint——非 200 收敛后读侧可查 Retry-After 提示
  GW-T1：同对象实现 ISSEGrokHint——非 200 收敛后读侧可查 x-should-retry 提示
  P0：同对象实现 ISSEBridge 全量——settled/pending 计数经 QI 单一出口可观测
  D4：同对象实现 ISSECancel——Cancel 时放行在飞 RoundTrip（桥令牌），防滞留 }
type
  TSSEErrorReader = class(TInterfacedObject, IReader, ISSEErrorAware,
    ISSERetryHint, ISSEGrokHint, ISSEBridge, ISSECancel)
  private
    FRd: IReader;
    FBridgeRef: IInterface;   { 保活：泵存活期桥不析构 }
    FBridge: TSSEBridge;      { 便捷强类型（= FBridgeRef）}
  public
    constructor Create(const ARd: IReader; const ABridgeRef: IInterface;
      ABridge: TSSEBridge);
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function TerminalError(out AMsg: string): Boolean;
    function LastRetryAfterMs: Int64;
    function LastShouldRetryHint: Integer;
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function PeakPendingBytes: SizeUInt;
    function PendingBytes: SizeUInt;
    function HasPendingData: Boolean;
    function IsSettledEmpty: Boolean;
    function IsDone: Boolean;
    function JoinFeeder(ATimeoutMs: Integer): Boolean;
    procedure CancelSSE;
  end;

constructor TSSEErrorReader.Create(const ARd: IReader;
  const ABridgeRef: IInterface; ABridge: TSSEBridge);
begin
  inherited Create;
  FRd := ARd;
  FBridgeRef := ABridgeRef;
  FBridge := ABridge;
end;

function TSSEErrorReader.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  LRem, LSlice: Int64;
begin
  Result := 0;
  if ACount = 0 then
    Exit(0);
  if (FRd = nil) or (FBridge = nil) then
    Exit(0);
  { 事件驱动 idle：有数据即直读（零拷贝复用：栈缓冲直达管道），无数据则
    条件变量切片等待 + 共享 idle 检查到期自收尾（单 feeder，无看门狗线程） }
  while True do
  begin
    if FBridge.IsSettledEmpty then
      Exit(0);
    if FBridge.HasPendingData then
      Break;
    if FBridge.FireIdleIfExpired then
      Exit(0);
    if FBridge.IsSettledEmpty then
      Exit(0);
    LRem := FBridge.IdleRemainingMs;
    if LRem <= 0 then
      Continue;
    LSlice := LRem;
    if LSlice > kSSEWaitGranMs then
      LSlice := kSSEWaitGranMs;
    FBridge.WaitForProgress(LSlice * 1000000);
  end;
  try
    Result := FRd.Read(ABuf, ACount);
  except
    Result := 0; { 读侧关闭竞态：按 EOF 收束，终端因经桥探测 }
  end;
  FBridge.NoteBytesRead(Result);
end;

function TSSEErrorReader.TerminalError(out AMsg: string): Boolean;
begin
  Result := FBridge.TerminalError(AMsg);
end;

{ K74：非 200 收敛后桥内已捕获解析值（<0 = 无头/超时降级） }
function TSSEErrorReader.LastRetryAfterMs: Int64;
begin
  Result := FBridge.RetryAfterMs;
end;

{ GW-T1：非 200 收敛后桥内已捕获 x-should-retry 解析值（-1 = 缺席/无头） }
function TSSEErrorReader.LastShouldRetryHint: Integer;
begin
  if FBridge = nil then
    Exit(-1);
  Result := FBridge.GrokHint;
end;

{ K3.2：ISSEBridge 探测面经装饰读侧透出（桥单源；门测 QI 观测峰值/pending/settled） }
procedure TSSEErrorReader.Finish(const AErrMsg: string);
begin
  FBridge.Finish(AErrMsg);
end;

function TSSEErrorReader.WaitForHeaders(out AStatus: Integer;
  out AErrMsg: string): Boolean;
begin
  Result := FBridge.WaitForHeaders(AStatus, AErrMsg);
end;

function TSSEErrorReader.WaitSettled(ATimeoutMs: Integer): Boolean;
begin
  Result := FBridge.WaitSettled(ATimeoutMs);
end;

function TSSEErrorReader.PeakPendingBytes: SizeUInt;
begin
  if FBridge = nil then
    Exit(0);
  Result := FBridge.PeakPendingBytes;
end;

function TSSEErrorReader.PendingBytes: SizeUInt;
begin
  if FBridge = nil then
    Exit(0);
  Result := FBridge.PendingBytes;
end;

function TSSEErrorReader.HasPendingData: Boolean;
begin
  if FBridge = nil then
    Exit(False);
  Result := FBridge.HasPendingData;
end;

function TSSEErrorReader.IsSettledEmpty: Boolean;
begin
  if FBridge = nil then
    Exit(True);
  Result := FBridge.IsSettledEmpty;
end;

function TSSEErrorReader.IsDone: Boolean;
begin
  if FBridge = nil then
    Exit(True);
  Result := FBridge.IsDone;
end;

{ P0 收割口经装饰读侧透出（认领语义，见 TSSEBridge.JoinFeeder） }
function TSSEErrorReader.JoinFeeder(ATimeoutMs: Integer): Boolean;
begin
  if FBridge = nil then
    Exit(True);
  Result := FBridge.JoinFeeder(ATimeoutMs);
end;

{ D4：活流取消传导——经桥取消令牌放行在飞 RoundTrip；桥已释放时空操作。
  泵 Cancel 经 QI 探测本面，无装饰（fake/canned 直通 reader）即仅置旗。 }
procedure TSSEErrorReader.CancelSSE;
begin
  if FBridge = nil then
    Exit;
  try
    FBridge.CancelTransport;
  except
    on E: TObject do ;
  end;
end;

type
  PSSEFeedArgs = ^TSSEFeedArgs;
  TSSEFeedArgs = record
    BridgeRef: IInterface;   { 保活桥（含管道写端）跨任务生命周期 }
    Core: IHttpTransport;
    HttpReq: IHttpRequest;
    Bridge: TSSEBridge;      { 便捷强类型访问（= BridgeRef）}
  end;

{ feeder：每流唯一可 join 线程——sink/头回调同步落在本线程，
  字节经有界管道流给读侧；收尾序 = 补状态 → 兜底拷贝 → 封口广播 → 池自清。
  K3.2 状态先行（头语义）：RoundTrip 返回后先 CaptureResponseMeta +
  SetStatusIfAbsent 放行 WaitForHeaders，OpenSSE 返回读端泵排空后，
  兜底拷贝再大也不卡 4KiB 管道（此前拷贝先行：大 body 在状态送达前写满
  管道即死锁——读侧无 Rd 可排空，idle 看门狗超时后报假因）。
  P0 生命周期=句柄池持有（create+桥持单槽+全局池计数）：认领语义（join 成功摘槽 /
  超时 detach 摘槽二选一，feeder 退出侧见已认领即跳过），主线程失败/收敛路径限时 join，
  未认领时 feeder 退出经 ClearFeederOnExit 自清
  （防自 join 死锁；TThreadPool per-request 池析构竞态同因弃用）。
  idle 由读侧/头等待事件驱动（共享检查+可配粒度），无第二看门狗线程 }
function SSEFeederProc(AData: Pointer): Pointer; cdecl;
var
  Args: PSSEFeedArgs;
  Resp: IHttpResponse;
  Msg: string;
begin
  Result := nil;
  Args := PSSEFeedArgs(AData);
  Resp := nil;
  Msg := '';
  try
    try
      Resp := Args^.Core.RoundTrip(Args^.HttpReq);
      { K74：RoundTrip 返回后响应头已定——捕获 Retry-After 解析值；
        状态先行放行读侧（K3.2 见上）。 }
      if Resp <> nil then
      begin
        Args^.Bridge.CaptureResponseMeta(Resp.Headers);
        Args^.Bridge.SetStatusIfAbsent(Integer(Resp.StatusCode));
      end
      else if Msg = '' then
        Msg := HttpNilResponseText;
      if (Resp <> nil) and (not Args^.Bridge.SawChunk) and (Resp.Body <> nil) then
      begin
        try
          Args^.Bridge.FallbackCopy(Resp.Body);
        except
          { 拷贝失败 = 体读半途中断：必须落错误定稿，绝不能 200 空文本成功
           （K69 最后一块）。异类同样封口（B10：feeder 线程不逃逸）。 }
          on E: ECore do
            Msg := HttpFallbackCopyText(E.Message);
          on E: ENextPasError do
            Msg := HttpFallbackCopyText(E.Message);
          on E: TObject do
            Msg := HttpFallbackCopyForeignText(CurrentExceptionMessage);
        end;
      end;
    except
      on E: ECore do
        Msg := HttpTransportErrorText(E.Message);
      on E: ENextPasError do
        Msg := HttpTransportErrorText(E.Message);
      { B10 feeder 兜底：core 系之外的异类异常也必须封口（本单元禁 SysUtils，
        on E: Exception 只认 core 系；TObject 全接 + CurrentExceptionMessage
        取因，无消息落类名）。旧代码逃逸线程 proc → Finish 永不执行 →
        WaitForHeaders 空转 5s 收束上限才报假因（K70 还可能再重试两次）；
        现即时 Finish 真因，K69「绝不静默定稿」补全最后一块。 }
      on E: TObject do
        Msg := HttpTransportErrorForeignText(CurrentExceptionMessage);
    end;
    Resp := nil;
    Args^.Bridge.Finish(Msg);
  finally
    try
      Args^.Bridge.ClearFeederOnExit; { 自清池槽：主线程后续 Join 即返，不自 join }
    except
      on E: TObject do ;
    end;
    Dispose(Args);
  end;
end;

{ K63:RoundTrip / OpenSSE 共用的请求构造段抽取。ABridge 非 nil 时挂
  活流三件套——ResponseBodyChunk 块 sink / ResponseStatus 头回调 /
  SkipBodyBuffer（字节只进 sink、不落快照）——总超时经 Req.TimeoutMs
  透传（0 = SSE/整包默认单源 transport LLMRequestTimeoutMs）；
  idle 由桥事件检查另行看守（见 OpenSSE 读侧/头等待共享检查）。
  AToken 非 nil 时挂取消令牌（idle 自收尾与 WaitForHeaders 取消共用）。 }
function BuildHttpRequest(const Req: TLLMHttpRequest;
  const ABridge: TSSEBridge; const AToken: IHttpCancelToken): IHttpRequest;
var
  B: THttpRequestBuilder;
  I: Integer;
  Method: THttpMethod;
  CT: string;
begin
  if UpperCase(Req.Method) = 'GET' then
    Method := hmGet
  else
    Method := hmPost;

  CT := Req.ContentType;
  if CT = '' then
    CT := 'application/json';

  B := THttpRequestBuilder.Create(Method, Req.URL);
  B := B.ContentType(CT);
  for I := 0 to High(Req.Headers) do
  begin
    if LowerCase(Req.Headers[I].Name) = 'content-type' then
      Continue;
    B := B.Header(Req.Headers[I].Name, Req.Headers[I].Value);
  end;
  B := B.Body(Req.Body);
  if AToken <> nil then
    B := B.CancelToken(AToken);
  if ABridge <> nil then
  begin
    B := B.ResponseBodyChunk(@ABridge.ChunkSink);
    B := B.ResponseStatus(@ABridge.StatusSink);
    B := B.SkipBodyBuffer;
    B := B.Timeout(LLMRequestTimeoutMs(Req, True));
  end
  else
    B := B.Timeout(LLMRequestTimeoutMs(Req, False));
  Result := B.Build;
end;

function ReadAllBody(const ABody: IReader): string;
var
  Buf: array[0..4095] of Byte;
  N: SizeInt;
  B: IStringBuilder;
begin
  Result := '';
  if ABody = nil then
    Exit;
  { P9: Builder 累积，避免逐块字符串拼接 O(n²) }
  B := MakeStringBuilder(8192);
  repeat
    N := SizeInt(ABody.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
      Break;
    B.AppendView(TStringView.Create(@Buf[0], N));
  until False;
  Result := B.ToString;
end;

constructor THttpLLMTransport.Create(const ACore: IHttpTransport);
begin
  inherited Create;
  FCore := ACore;
  FLastCoreUrl := '';
  FLastMethod := '';
  FLastTimeoutMs := 0;
  FLastIdleMs := 0;
end;

function THttpLLMTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
var
  HttpReq: IHttpRequest;
  HttpResp: IHttpResponse;
begin
  Result := EmptyLLMResponse;
  if FCore = nil then
  begin
    Result.Status := 500;
    Result.Body := HttpNoTransportText;
    Result.ContentType := 'text/plain';
    Exit;
  end;

  HttpReq := BuildHttpRequest(Req, nil, nil);
  FLastCoreUrl := Req.URL;
  FLastMethod := Req.Method;
  try
    HttpResp := FCore.RoundTrip(HttpReq);
  except
    on E: ECore do
    begin
      { M1（2026-11-26 全仓审查）：**必须给合法可重试码**。
        旧实现置 0，而 MapHttpStatusToLLMError 对 0 走末位 else → lecOther
        （终态），TRuntimeRetry.ErrorRetryable 只认 lecRateLimited/lecTransport
        ⇒ 连接超时/DNS/TLS/对端重置这类瞬态失败**一次不重试**。
        同文件读体腿已特意置 500 以产 lecTransport，此处对齐同源语义。 }
      Result.Status := 500;
      Result.Body := HttpTransportErrorText(E.Message);
      Result.ContentType := 'text/plain';
      Exit;
    end;
    on E: ENextPasError do
    begin
      Result.Status := 500;
      Result.Body := HttpTransportErrorText(E.Message);
      Result.ContentType := 'text/plain';
      Exit;
    end;
  end;
  if HttpResp = nil then
  begin
    { M1 同腿：nil 响应同样是传输层失败，置 500 保持可重试。 }
    Result.Status := 500;
    Result.Body := HttpNilResponseText;
    Result.ContentType := 'text/plain';
    Exit;
  end;
  Result.Status := Integer(HttpResp.StatusCode);
  try
    Result.Body := ReadAllBody(HttpResp.Body);
  except
    { R919：体读半途中断 = 传输层失败。旧 bare except 吞成「200 + 空 body」
      → 下游 Parse*NonStream('') → lecProtocolMalformed（谎报协议坏帧且丢
      瞬态重试）。与 FCore 抛异常 / nil core 的既有惯例一致：置 >=500 的
      transport-class 状态 + 错误文面，让下游 RaiseStatusError 产 lecTransport。
      文面复用 K69 流式 OpenSSE 收口的单源（HttpFallbackCopyText /
      HttpFallbackCopyForeignText），异类同样封口（B10 同款）。 }
    on E: ECore do
    begin
      Result.Status := 500;
      Result.Body := HttpFallbackCopyText(E.Message);
      Result.ContentType := 'text/plain';
    end;
    on E: ENextPasError do
    begin
      Result.Status := 500;
      Result.Body := HttpFallbackCopyText(E.Message);
      Result.ContentType := 'text/plain';
    end;
    on E: TObject do
    begin
      Result.Status := 500;
      Result.Body := HttpFallbackCopyForeignText(CurrentExceptionMessage);
      Result.ContentType := 'text/plain';
    end;
  end;
  if HttpResp.Headers <> nil then
  begin
    Result.ContentType := HttpResp.Headers.Get('content-type');
    { 转发 rate-limit / retry 相关头，供 429 Retry-After 诚实上送 }
    if HttpResp.Headers.Get('retry-after') <> '' then
      AppendLLMHeader(Result.Headers, 'Retry-After',
        HttpResp.Headers.Get('retry-after'));
    if HttpResp.Headers.Get('retry-after-ms') <> '' then
      AppendLLMHeader(Result.Headers, 'retry-after-ms',
        HttpResp.Headers.Get('retry-after-ms'));
  end;
end;

{ K63/K65 真流式：SSE 活流出站。200 响应头到达即返回（状态经头回调握手），
  body 经管道 reader 渐进可读；True 时 AStatus 可能非 200（调用方应读尽
  ABody 走状态映射）。K74 起：非 200 走确定性收敛（排空+限时收束），
  Retry-After 解析值经读侧 ISSERetryHint 探测面透出。P0 起：feeder 可 join
  句柄池持有（桥单槽+全局计数），头失败排空至 EOF 限时收束，错误体封顶，
  settled/pending 经 ISSEBridge 可观测。既有缺口：头后传输
  中断呈现为流 EOF（无错误通道，K69 部分缓解）；读侧中途弃读依赖 pump
  排空纪律。锚三家：codex codex-api / grok-build sampler 均 eventsource_stream
  字节流增量解码 }
function THttpLLMTransport.OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
  out ABody: IReader; out AErr: string): Boolean;
var
  Bridge: ISSEBridge;
  Rd: IPipeReader;
  Wr: IPipeWriter;
  Th: TPlatformThreadHandle;
  Args: PSSEFeedArgs;
  Token: IHttpCancelToken;
  LBuf2: array[0..4095] of Byte;
  LN2: SizeUInt;
  LBld: IStringBuilder;
  LAccBytes: SizeUInt;
  LStart: UInt64;
begin
  AStatus := 0;
  ABody := nil;
  AErr := '';
  Result := False;
  if FCore = nil then
  begin
    AErr := HttpNoTransportText;
    Exit;
  end;

  FLastCoreUrl := Req.URL;
  FLastMethod := Req.Method;
  FLastTimeoutMs := LLMRequestTimeoutMs(Req, True);
  if Req.IdleTimeoutMs > 0 then
    FLastIdleMs := Req.IdleTimeoutMs
  else
    FLastIdleMs := CODE888_SSE_IDLE_TIMEOUT_MS;

  CreatePipe(Rd, Wr);
  Bridge := TSSEBridge.Create(Wr, Req.IdleTimeoutMs);
  Wr := nil;   { 写端所有权移交桥（Finish/析构封口） }

  Token := NewHttpCancelToken;
  (Bridge as TSSEBridge).SetCancelToken(Token);
  New(Args);
  Args^.BridgeRef := Bridge;
  Args^.Core := FCore;
  Args^.HttpReq := BuildHttpRequest(Req, Bridge as TSSEBridge, Token);
  Args^.Bridge := Bridge as TSSEBridge;
  { T2 feeder 有界：建流前试取位，满即具名 shed（不建流、不占位、不建线程）。
    取位与 SetFeederHandle 配对：取位后 create 失败即归还（FeederPoolRemove(nil)
    为无操作，需显式归还——此处以 ReleaseFeederSlot 占位计数配对）。 }
  if not FeederTryAcquire then
  begin
    Dispose(Args);
    AErr := HttpFeederBusyText;
    Bridge.Finish(AErr);
    Bridge := nil;
    Rd := nil;
    Exit;
  end;
  { 占位计数：SetFeederHandle 的 FeederPoolAdd(Th) 只在 create 成功后执行；
    取位成功但 create 失败时归还占位（bridge 侧无 feeder 退出自清）。 }
  if platform_thread_create(Th, @SSEFeederProc, Args) <> 0 then
  begin
    FeederReleaseSlot;
    Dispose(Args);
    AErr := HttpFeederSpawnFailedText;
    Bridge.Finish(AErr);   { 封口管道，防读侧悬挂 }
    Bridge := nil;
    Rd := nil;
    Exit;
  end;
  { P0 可 join 句柄池持有：桥持单槽+全局池计数，替代 detach（限时 join 收束） }
  (Bridge as TSSEBridge).SetFeederHandle(Th);

  if not Bridge.WaitForHeaders(AStatus, AErr) then
  begin
    { P0 头失败确定性收束：排空管道至 EOF（防 4KiB 死锁，丢弃不保留），
      限时 kSSEErrSettleMs 等收束后 join 句柄（超时认领 detach 摘槽，退出侧跳过；读端关闭后析构二次 Join 确认）。 }
    LStart := GetTickCount64;
    repeat
      if GetTickCount64 - LStart > UInt64(kSSEErrSettleMs) then
        Break;
      if (Bridge as TSSEBridge).IsSettledEmpty then
        Break;
      if not (Bridge as TSSEBridge).HasPendingData then
      begin
        (Bridge as TSSEBridge).WaitForProgress(Int64(kSSEWaitGranMs) * 1000000);
        Continue;
      end;
      try
        LN2 := Rd.Read(LBuf2[0], SizeOf(LBuf2));
      except
        Break;
      end;
      if LN2 = 0 then
      begin
        if (Bridge as TSSEBridge).IsDone then
          Break;
        (Bridge as TSSEBridge).WaitForProgress(Int64(kSSEWaitGranMs) * 1000000);
        Continue;
      end;
    until False;
    Bridge.WaitSettled(kSSEErrSettleMs);
    (Bridge as TSSEBridge).JoinFeeder(kSSEErrSettleMs);
    Rd := nil;
    Bridge := nil;
    Exit;
  end;
  if AStatus <> 200 then
  begin
    { K74：非 200 确定性收敛——排空管道至 EOF（防有界管道死锁），限时等
      feeder 收束（Finish 广播后响应头已定、Retry-After 已捕获），body 以
      缓冲 reader 返还（调用方读尽作错误详情的语义不变）。收束超时降级 =
      无提示继续（语义同 K70）。错误体封顶防病态大 body 撑内存 }
    LBld := MakeStringBuilder(8192);
    LAccBytes := 0;
    LStart := GetTickCount64;
    repeat
      if GetTickCount64 - LStart > UInt64(kSSEErrSettleMs) then
        Break;
      { 事件排空：有数据才读（防管道空阻塞），无数据切片等收束 }
      if (Bridge as TSSEBridge).IsSettledEmpty then
        Break;
      if not (Bridge as TSSEBridge).HasPendingData then
      begin
        (Bridge as TSSEBridge).WaitForProgress(Int64(kSSEWaitGranMs) * 1000000);
        Continue;
      end;
      try
        LN2 := Rd.Read(LBuf2[0], SizeOf(LBuf2));
      except
        Break;
      end;
      if LN2 = 0 then
      begin
        if (Bridge as TSSEBridge).IsDone then
          Break;
        (Bridge as TSSEBridge).WaitForProgress(Int64(kSSEWaitGranMs) * 1000000);
        Continue;
      end;
      { 管道排空系内部搬运（串拷贝）：不扣 FPending，留给装饰读侧按串交付扣减 }
      if LAccBytes < kSSEErrBodyCap then
      begin
        LBld.AppendView(TStringView.Create(@LBuf2[0], LN2));
        Inc(LAccBytes, LN2);
      end;
    until False;
    Bridge.WaitSettled(kSSEErrSettleMs);
    { P0 收敛即 join：feeder 已 Finish，自清后此 join 即返并摘池槽（超时认领 detach 摘槽，退出侧见已认领即跳过） }
    (Bridge as TSSEBridge).JoinFeeder(kSSEErrSettleMs);
    Rd := nil;
    { K74：缓冲 reader 也走装饰器——ISSERetryHint/ISSEErrorAware 探测面
      在非 200 收敛路径同样可用（QI 单一出口） }
    ABody := TSSEErrorReader.Create(
      TStringLLMReader.Create(LBld.ToString), Bridge, Bridge as TSSEBridge);
    Result := True;
    Exit;
  end;
  { K69：装饰读侧——EOF 时可探测头后传输中断（桥引用随 reader 保活） }
  ABody := TSSEErrorReader.Create(Rd, Bridge, Bridge as TSSEBridge);
  Result := True;
end;

constructor TCannedCoreHttpTransport.Create(AStatus: THttpStatus; const ABody: string);
begin
  inherited Create;
  FStatus := AStatus;
  FBody := ABody;
  FLastMethod := '';
  FLastUrl := '';
  FLastBodyLen := 0;
  FLastAuth := '';
  FHdrName := '';
  FHdrValue := '';
end;

{ K74：注入单个响应头（如 retry-after）；空名 = 不注入 }
procedure TCannedCoreHttpTransport.SetRetryHeader(const AName, AValue: string);
begin
  FHdrName := AName;
  FHdrValue := AValue;
end;

function TCannedCoreHttpTransport.RoundTrip(const AReq: IHttpRequest): IHttpResponse;
var
  H: IHttpHeaders;
  BodyText: string;
begin
  FLastMethod := HttpMethodToStr(AReq.Method);
  try
    FLastUrl := AReq.Url.ToString;
  except
    FLastUrl := AReq.Path;
  end;
  if AReq.ContentLength > 0 then
    FLastBodyLen := Integer(AReq.ContentLength)
  else
  begin
    BodyText := ReadAllBody(AReq.Body);
    FLastBodyLen := Length(BodyText);
  end;
  if AReq.Headers <> nil then
    FLastAuth := AReq.Headers.Get('authorization');
  H := NewHttpHeaders;
  if FHdrName <> '' then
    H.SetHeader(FHdrName, FHdrValue);
  Result := NewResponse(FStatus, H, FBody);
end;

initialization
  GSEELiveMu := Mutex;
  GFeederMu := Mutex;

finalization
  GFeederMu := nil;
  GSEELiveMu := nil;

end.
