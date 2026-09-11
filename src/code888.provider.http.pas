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
  public
    constructor Create(const ACore: IHttpTransport);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    function OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
      out ABody: IReader; out AErr: string): Boolean;
    property Core: IHttpTransport read FCore;
    property LastCoreUrl: string read FLastCoreUrl;
    property LastMethod: string read FLastMethod;
  end;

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
  { SSE 桥持有接口：OpenSSE 经此持有桥引用（方法调用即 use，
    引用计数保活跨线程交接与提前退出，无需额外持有变量） }
  ISSEBridge = interface
    ['{E7B21C40-9D3F-4A6B-8C1D-5F0A9B2C4D6E}']
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    function WaitSettled(ATimeoutMs: Integer): Boolean;
  end;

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
    FLastActivityMs: UInt64; { idle 看门狗：最近块/头/建桥时刻 }
    FIdleLimitMs: Int64;     { idle 看门狗：超此毫秒无活动即终端错误 }
  public
    constructor Create(const AWriter: IPipeWriter; AIdleLimitMs: Int64);
    destructor Destroy; override;
    procedure SetCancelToken(const AToken: IHttpCancelToken);
    procedure ChunkSink(const AData: PByte; ASize: SizeUInt);
    procedure StatusSink(const AStatus: THttpStatus);
    procedure SetStatusIfAbsent(AStatus: Integer);
    procedure FallbackCopy(const R: IReader);
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    { K69：头后终端错误探测——FDone 且带错误消息（读侧见 EOF 时询问；
      干净收束 Finish('') → False）。与 FErrMsg 同锁，先于写端封口置位 }
    function TerminalError(out AMsg: string): Boolean;
    { K74：feeder 收束前捕获响应头 Retry-After 解析值（RoundTrip 返回后
      头已定；单写者 feeder 线程，锁内落值） }
    procedure CaptureResponseMeta(const AHeaders: IHttpHeaders);
    { idle 看门狗：原子判定+取因（不封口；调用方 Finish 幂等收尾）。
      看门狗与 feeder 谁先 Finish 谁定因：看门狗先封口再 Cancel，
      feeder 后续 Finish 为空操作，终端因恒为 idle。 }
    function TryFireIdleTimeout(out AMsg: string): Boolean;
    function IsDone: Boolean;
    { K74：限时等 feeder 收束（Finish 广播）——True=已收束（头/元数据确定），
      False=超时（降级为无提示，语义同 K70） }
    function WaitSettled(ATimeoutMs: Integer): Boolean;
    function RetryAfterMs: Int64;
    property SawChunk: Boolean read FSawChunk;
  end;

constructor TSSEBridge.Create(const AWriter: IPipeWriter; AIdleLimitMs: Int64);
begin
  inherited Create;
  FWriter := AWriter;
  FMu := Mutex;
  FCond := CondVar;
  FRetryAfterMs := -1;
  FLastActivityMs := GetTickCount64;
  if AIdleLimitMs > 0 then
    FIdleLimitMs := AIdleLimitMs
  else
    FIdleLimitMs := CODE888_SSE_IDLE_TIMEOUT_MS;
end;

destructor TSSEBridge.Destroy;
begin
  if FWriter <> nil then
    FWriter.Close;   { 防呆：feeder 异常未走 Finish 时放行读侧 EOF }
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

procedure TSSEBridge.ChunkSink(const AData: PByte; ASize: SizeUInt);
var
  LWriter: IPipeWriter;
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
  try
    { 有界管道满则阻塞——读侧泵推进即释放；读侧已弃时写入失败即丢弃 }
    LWriter.Write(AData^, ASize);
  except
    ;   { cdecl 边界内吞异常（含读侧关闭 EIOError） }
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
begin
  if R = nil then
    Exit;
  repeat
    N := SizeUInt(R.Read(Buf[0], SizeOf(Buf)));
    if N = 0 then
      Break;
    FWriter.Write(Buf[0], N);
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
      Exit;   { 幂等：看门狗与 feeder 竞态只首个定因 }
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

function TSSEBridge.IsDone: Boolean;
begin
  FMu.Acquire;
  try
    Result := FDone;
  finally
    FMu.Release;
  end;
end;

function TSSEBridge.WaitForHeaders(out AStatus: Integer;
  out AErrMsg: string): Boolean;
var
  LIdle: Integer;
begin
  Result := False;
  AStatus := 0;
  AErrMsg := '';
  FMu.Acquire;
  try
    LIdle := 0;
    while (not FHasStatus) and (not FDone) do
    begin
      if (FCancelToken <> nil) and FCancelToken.IsCanceled then
      begin
        AErrMsg := 'http transport: cancelled';
        Break;
      end;
      if not FCond.WaitTimeout(FMu, 100000000) then   { 100ms 无信号 }
      begin
        Inc(LIdle);
        if LIdle >= 1200 then   { 120s 防呆上限；正常由 transport deadline 收尾 }
          Break;
      end
      else
        LIdle := 0;
    end;
    if FHasStatus then
    begin
      AStatus := FStatus;
      Result := True;
    end
    else
    begin
      AErrMsg := FErrMsg;
      if AErrMsg = '' then
        AErrMsg := 'http transport: sse headers not received';
    end;
  finally
    FMu.Release;
  end;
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

{ K74：feeder 在 RoundTrip 返回后调用——响应头此时已定。解析值锁内落置；
  无头/解析失败保持 -1（不臆造） }
procedure TSSEBridge.CaptureResponseMeta(const AHeaders: IHttpHeaders);
var
  R: Int64;
begin
  if AHeaders = nil then
    Exit;
  R := ParseRetryAfterValueMs('retry-after-ms',
    AHeaders.Get('retry-after-ms'));
  if R < 0 then
    R := ParseRetryAfterValueMs('retry-after', AHeaders.Get('retry-after'));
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
      if not FCond.WaitTimeout(FMu, 100000000) then   { 100ms 无信号 }
      begin
        Inc(LWaited);
        if LWaited * 100 >= ATimeoutMs then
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
    ISSERetryHint)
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
begin
  Result := FRd.Read(ABuf, ACount);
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

type
  PSSEFeedArgs = ^TSSEFeedArgs;
  TSSEFeedArgs = record
    BridgeRef: IInterface;   { 保活桥（含管道写端）跨任务生命周期 }
    Core: IHttpTransport;
    HttpReq: IHttpRequest;
    Bridge: TSSEBridge;      { 便捷强类型访问（= BridgeRef）}
  end;

{ SSE idle 看门狗（与 feeder 并行的分离线程）：100ms 切片查桥；
  超限 → 先 Finish 定 idle 因，再 Cancel 令牌放 feeder 线程（core 读侧
  短切片轮询中止），后到的 feeder Finish 为空操作。收束即退，无泄漏。 }
type
  PIdleWatchArgs = ^TIdleWatchArgs;
  TIdleWatchArgs = record
    BridgeRef: IInterface;   { 保活桥跨线程生命周期 }
    Bridge: TSSEBridge;
    Token: IHttpCancelToken;
  end;

function SSEIdleWatchProc(AData: Pointer): Pointer; cdecl;
var
  Args: PIdleWatchArgs;
  Msg: string;
begin
  Result := nil;
  Args := PIdleWatchArgs(AData);
  try
    while not Args^.Bridge.IsDone do
    begin
      platform_thread_sleep_ns(100 * 1000000);
      if Args^.Bridge.TryFireIdleTimeout(Msg) then
      begin
        Args^.Bridge.Finish(Msg);
        if Args^.Token <> nil then
          try
            Args^.Token.Cancel;
          except
            on E: TObject do ;   { 分离线程不逃逸；feeder 侧自有封口 }
          end;
        Break;
      end;
    end;
  finally
    Dispose(Args);
  end;
end;

{ feeder：RoundTrip 全程在此专用分离线程——sink/头回调同步落在本线程，
  字节经有界管道流给读侧；收尾序 = 兜底拷贝 → 补状态 → 封口广播。
  线程生命周期=任务生命周期（create+detach）：无池析构竞态
  （TThreadPool.Destroy 只置标志不 join，per-request 池必踩已释放互斥量） }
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
      if (not Args^.Bridge.SawChunk) and (Resp.Body <> nil) then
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
      { K74：RoundTrip 返回后响应头已定——捕获 Retry-After 解析值 }
      if Resp <> nil then
        Args^.Bridge.CaptureResponseMeta(Resp.Headers);
      Args^.Bridge.SetStatusIfAbsent(Integer(Resp.StatusCode));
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
  SkipBodyBuffer（字节只进 sink、不落快照）——并把整包超时放宽为
  SSE 长读窗口（10min 总上限；idle 由桥看门狗另行看守，见 OpenSSE）。
  AToken 非 nil 时挂取消令牌（看门狗 idle/fire 与 WaitForHeaders 取消共用）。 }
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
    B := B.Timeout(600000);
  end
  else
    B := B.Timeout(30000);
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
  WArgs: PIdleWatchArgs;
  WTh: TPlatformThreadHandle;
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
  platform_thread_detach(Th);   { 线程随任务自灭；不 join（无人可 join） }
  { idle 看门狗与 feeder 并行：超限先 Finish 定 idle 因再 Cancel 放行 feeder。
    看门狗起不来也不阻塞开流（10min 总上限仍在，注释记一笔）。 }
  New(WArgs);
  WArgs^.BridgeRef := Bridge;
  WArgs^.Bridge := Bridge as TSSEBridge;
  WArgs^.Token := Token;
  if platform_thread_create(WTh, @SSEIdleWatchProc, WArgs) <> 0 then
  begin
    Dispose(WArgs);
    { 无看门狗降级：总超时仍兜底，idle 挂死风险回退到 v1 语义 }
  end
  else
    platform_thread_detach(WTh);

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
      LN2 := Rd.Read(LBuf2[0], SizeOf(LBuf2));
      if LN2 = 0 then
        Break;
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

end.
