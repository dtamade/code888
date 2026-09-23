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
  门测经 QI 观测在途高水位有界；实现体仍在 implementation（桥内部不外泄）。 }
type
  ISSEBridge = interface
    ['{E7B21C40-9D3F-4A6B-8C1D-5F0A9B2C4D6E}']
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function PeakPendingBytes: SizeUInt;
  end;

{ 保活证明：当前存活桥计数（Create+1/Destroy-1；读侧持有期间不归零） }
function SSEBridgeLiveCount: Integer;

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
  nextpas.core.errors,
  nextpas.core.exception,
  nextpas.core.io.pipe,
  nextpas.core.sync,
  nextpas.core.time,
  nextpas.core.platform.thread;

const
  kSSEErrBodyCap = CODE888_SSE_ERR_BODY_CAP;   { K74：非 200 错误体累积上限；单源 }
  kSSEErrSettleMs = CODE888_SSE_ERR_SETTLE_MS; { K74：feeder 收束限时；单源 }
  kSSEWaitGranMs = 50; { 事件等待可配粒度：条件变量切片（单源，无 100ms 写死） }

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
    FCancelToken: IHttpCancelToken;
    FLastActivityMs: UInt64; { idle 事件：最近块/头/建桥时刻 }
    FIdleLimitMs: Int64;     { idle 事件：超此毫秒无活动即终端错误 }
    FPending: SizeUInt; { 在途字节（写-读差）：读侧事件等待谓词 }
    FPeakPending: SizeUInt; { K3.2：在途高水位（背压上限可观测；只增不减，锁内维护） }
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
    { K74：限时等 feeder 收束（Finish 广播）——True=已收束（头/元数据确定），
      False=超时（降级为无提示，语义同 K70） }
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function RetryAfterMs: Int64;
    property SawChunk: Boolean read FSawChunk;
  end;

var
  GSEELiveBridges: Integer;
  GSEELiveMu: INativeMutex;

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

constructor TSSEBridge.Create(const AWriter: IPipeWriter; AIdleLimitMs: Int64);
begin
  inherited Create;
  FWriter := AWriter;
  FMu := Mutex;
  FCond := CondVar;
  FRetryAfterMs := -1;
  FPending := 0;
  FPeakPending := 0;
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
  LOk := False;
  try
    { 有界管道满则阻塞——读侧泵推进即释放；读侧已弃时写入失败即丢弃 }
    LWriter.Write(AData^, ASize);
    LOk := True;
  except
    ;   { cdecl 边界内吞异常（含读侧关闭 EIOError） }
  end;
  if LOk then
  begin
    FMu.Acquire;
    try
      Inc(FPending, ASize);
      if FPending > FPeakPending then
        FPeakPending := FPending;
      FCond.Broadcast; { 事件唤醒：读侧等待谓词 }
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
      AMsg := 'http transport error: sse idle timeout (no chunk for ' +
        IntToStr(FIdleLimitMs) + ' ms)';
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
        AErrMsg := 'http transport: cancelled';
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
          LMsg := 'http transport error: sse idle timeout (no chunk for ' +
            IntToStr(FIdleLimitMs) + ' ms)';
          FErrMsg := LMsg;
          FDone := True;
          FCond.Broadcast;
          LWriter := FWriter;
          FWriter := nil;
        end;
        if LWaitedMs >= 120000 then   { 120s 防呆上限；正常由 transport deadline 收尾 }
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
          AErrMsg := 'http transport: sse headers not received';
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
  { 锁外取消在飞 RoundTrip（锁内已定因，避免搬运死锁） }
  if (not Result) and (Pos('idle timeout', AErrMsg) > 0) then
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
  经 transport 头重载单调（秒/ms/date 全链），无头/解析失败保持 -1 不臆造 }
procedure TSSEBridge.CaptureResponseMeta(const AHeaders: IHttpHeaders);
var
  R: Int64;
begin
  R := ParseRetryAfterMs(AHeaders);
  if R < 0 then
    Exit;
  FMu.Acquire;
  try
    FRetryAfterMs := R;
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

{ K69：读侧装饰器——Read 直通管道；携带桥引用（保活 + 终端错误探测面）。
  泵 QueryInterface ISSEErrorAware 探测能力，无装饰 = 干净 EOF 语义。
  K74：同对象实现 ISSERetryHint——非 200 收敛后读侧可查 Retry-After 提示 }
type
  TSSEErrorReader = class(TInterfacedObject, IReader, ISSEErrorAware,
    ISSERetryHint, ISSEBridge)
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
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function PeakPendingBytes: SizeUInt;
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

{ K3.2：ISSEBridge 探测面经装饰读侧透出（桥单源；门测 QI 观测峰值） }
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
  Result := FBridge.PeakPendingBytes;
end;

type
  PSSEFeedArgs = ^TSSEFeedArgs;
  TSSEFeedArgs = record
    BridgeRef: IInterface;   { 保活桥（含管道写端）跨任务生命周期 }
    Core: IHttpTransport;
    HttpReq: IHttpRequest;
    Bridge: TSSEBridge;      { 便捷强类型访问（= BridgeRef）}
  end;

{ feeder：每流唯一分离线程——sink/头回调同步落在本线程，
  字节经有界管道流给读侧；收尾序 = 补状态 → 兜底拷贝 → 封口广播。
  K3.2 状态先行（头语义）：RoundTrip 返回后先 CaptureResponseMeta +
  SetStatusIfAbsent 放行 WaitForHeaders，OpenSSE 返回读端泵排空后，
  兜底拷贝再大也不卡 4KiB 管道（此前拷贝先行：大 body 在状态送达前写满
  管道即死锁——读侧无 Rd 可排空，idle 看门狗超时后报假因）。
  线程生命周期=任务生命周期（create+detach）：无池析构竞态
  （TThreadPool.Destroy 只置标志不 join，per-request 池必踩已释放互斥量）。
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
        Msg := 'http transport: nil response';
      if (Resp <> nil) and (not Args^.Bridge.SawChunk) and (Resp.Body <> nil) then
      begin
        try
          Args^.Bridge.FallbackCopy(Resp.Body);
        except
          { 拷贝失败 = 体读半途中断：必须落错误定稿，绝不能 200 空文本成功
           （K69 最后一块）。异类同样封口（B10：feeder 线程不逃逸）。 }
          on E: ECore do
            Msg := 'http transport error: fallback copy: ' + E.Message;
          on E: ENextPasError do
            Msg := 'http transport error: fallback copy: ' + E.Message;
          on E: TObject do
            Msg := 'http transport error: fallback copy foreign: ' + CurrentExceptionMessage;
        end;
      end;
    except
      on E: ECore do
        Msg := 'http transport error: ' + E.Message;
      on E: ENextPasError do
        Msg := 'http transport error: ' + E.Message;
      { B10 feeder 兜底：core 系之外的异类异常也必须封口（本单元禁 SysUtils，
        on E: Exception 只认 core 系；TObject 全接 + CurrentExceptionMessage
        取因，无消息落类名）。旧代码逃逸线程 proc → Finish 永不执行 →
        WaitForHeaders 空转 120s 才报假因（K70 还可能再重试两次）；
        现即时 Finish 真因，K69「绝不静默定稿」补全最后一块。 }
      on E: TObject do
        Msg := 'http transport error: foreign: ' + CurrentExceptionMessage;
    end;
    Resp := nil;
    Args^.Bridge.Finish(Msg);
  finally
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
    Result.Body := 'http transport: no IHttpTransport';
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
      Result.Status := 0;
      Result.Body := 'http transport error: ' + E.Message;
      Result.ContentType := 'text/plain';
      Exit;
    end;
    on E: ENextPasError do
    begin
      Result.Status := 0;
      Result.Body := 'http transport error: ' + E.Message;
      Result.ContentType := 'text/plain';
      Exit;
    end;
  end;
  if HttpResp = nil then
  begin
    Result.Status := 0;
    Result.Body := 'http transport: nil response';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  Result.Status := Integer(HttpResp.StatusCode);
  try
    Result.Body := ReadAllBody(HttpResp.Body);
  except
    Result.Body := '';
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
  Retry-After 解析值经读侧 ISSERetryHint 探测面透出。既有缺口：头后传输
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
    AErr := 'http transport: no IHttpTransport';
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
  if platform_thread_create(Th, @SSEFeederProc, Args) <> 0 then
  begin
    Dispose(Args);
    AErr := 'http transport: sse feeder spawn failed';
    Bridge.Finish(AErr);   { 封口管道，防读侧悬挂 }
    Bridge := nil;
    Rd := nil;
    Exit;
  end;
  platform_thread_detach(Th);   { 每流单 feeder 自灭；不 join（无人可 join） }

  if not Bridge.WaitForHeaders(AStatus, AErr) then
  begin
    Rd := nil;   { 放弃读端：feeder 后续写入失败即丢弃 }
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

finalization
  GSEELiveMu := nil;

end.
