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
  public
    constructor Create(AStatus: THttpStatus; const ABody: string);
    function RoundTrip(const AReq: IHttpRequest): IHttpResponse;
    property LastMethod: string read FLastMethod;
    property LastUrl: string read FLastUrl;
    property LastBodyLen: Integer read FLastBodyLen;
    property LastAuth: string read FLastAuth;
  end;

implementation

uses
  nextpas.core.errors,
  nextpas.core.io.pipe,
  nextpas.core.sync,
  nextpas.core.platform.thread;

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
  { SSE 桥：feeder 线程与读侧的握手点 + 块 sink。
    所有回调都在 feeder 线程（RoundTrip 同步派发）→ 状态字段单写者；
    读侧仅经 WaitForHeaders 握手后读取。ChunkSink 跨 llhttp cdecl 边界，
    绝不抛出 }
  TSSEBridge = class(TInterfacedObject)
  private
    FWriter: IPipeWriter;
    FMu: INativeMutex;
    FCond: ICondVar;
    FStatus: Integer;
    FHasStatus: Boolean;
    FDone: Boolean;
    FErrMsg: string;
    FSawChunk: Boolean;
  public
    constructor Create(const AWriter: IPipeWriter);
    destructor Destroy; override;
    procedure ChunkSink(const AData: PByte; ASize: SizeUInt);
    procedure StatusSink(const AStatus: THttpStatus);
    procedure SetStatusIfAbsent(AStatus: Integer);
    procedure FallbackCopy(const R: IReader);
    procedure Finish(const AErrMsg: string);
    function WaitForHeaders(out AStatus: Integer; out AErrMsg: string): Boolean;
    { K69：头后终端错误探测——FDone 且带错误消息（读侧见 EOF 时询问；
      干净收束 Finish('') → False）。与 FErrMsg 同锁，先于写端封口置位 }
    function TerminalError(out AMsg: string): Boolean;
    property SawChunk: Boolean read FSawChunk;
  end;

constructor TSSEBridge.Create(const AWriter: IPipeWriter);
begin
  inherited Create;
  FWriter := AWriter;
  FMu := Mutex;
  FCond := CondVar;
end;

destructor TSSEBridge.Destroy;
begin
  if FWriter <> nil then
    FWriter.Close;   { 防呆：feeder 异常未走 Finish 时放行读侧 EOF }
  inherited Destroy;
end;

procedure TSSEBridge.ChunkSink(const AData: PByte; ASize: SizeUInt);
begin
  if (AData = nil) or (ASize = 0) then
    Exit;
  FMu.Acquire;
  try
    FSawChunk := True;
  finally
    FMu.Release;
  end;
  try
    { 有界管道满则阻塞——读侧泵推进即释放；读侧已弃时写入失败即丢弃 }
    FWriter.Write(AData^, ASize);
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
begin
  FMu.Acquire;
  try
    FErrMsg := AErrMsg;
    FDone := True;
    FCond.Broadcast;
  finally
    FMu.Release;
  end;
  FWriter.Close;   { 写侧封口在广播后：读侧排空即见 EOF }
  FWriter := nil;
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

{ K69：读侧装饰器——Read 直通管道；携带桥引用（保活 + 终端错误探测面）。
  泵 QueryInterface ISSEErrorAware 探测能力，无装饰 = 干净 EOF 语义 }
type
  TSSEErrorReader = class(TInterfacedObject, IReader, ISSEErrorAware)
  private
    FRd: IReader;
    FBridgeRef: IInterface;   { 保活：泵存活期桥不析构 }
    FBridge: TSSEBridge;      { 便捷强类型（= FBridgeRef）}
  public
    constructor Create(const ARd: IReader; const ABridgeRef: IInterface;
      ABridge: TSSEBridge);
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
    function TerminalError(out AMsg: string): Boolean;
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

type
  PSSEFeedArgs = ^TSSEFeedArgs;
  TSSEFeedArgs = record
    BridgeRef: IInterface;   { 保活桥（含管道写端）跨任务生命周期 }
    Core: IHttpTransport;
    HttpReq: IHttpRequest;
    Bridge: TSSEBridge;      { 便捷强类型访问（= BridgeRef）}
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
          on E: ECore do ;
        end;
      end;
      Args^.Bridge.SetStatusIfAbsent(Integer(Resp.StatusCode));
    except
      on E: ECore do
        Msg := 'http transport error: ' + E.Message;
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
  SSE 长读窗口（10min；core 无 idle-read 超时前的 v1 上限，诚实缺口） }
function BuildHttpRequest(const Req: TLLMHttpRequest;
  const ABridge: TSSEBridge): IHttpRequest;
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
  if ABridge <> nil then
  begin
    B := B.ResponseBodyChunk(@ABridge.ChunkSink);
    B := B.ResponseStatus(@ABridge.StatusSink);
    B := B.SkipBodyBuffer;
    B := B.Timeout(600000);
  end;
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

  HttpReq := BuildHttpRequest(Req, nil);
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

{ K63/K65 真流式：SSE 活流出站。响应头到达即返回（状态经头回调握手），
  body 经管道 reader 渐进可读；True 时 AStatus 可能非 200（调用方应读尽
  ABody 走状态映射）。已知缺口 v1：Retry-After 头不转发（上层取 -1）；
  头后传输中断呈现为流 EOF（无错误通道）；读侧中途弃读依赖 pump 排空纪律。
  锚三家：codex codex-api / grok-build sampler 均 eventsource_stream
  字节流增量解码 }
function THttpLLMTransport.OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
  out ABody: IReader; out AErr: string): Boolean;
var
  Bridge: TSSEBridge;
  HoldRef: IInterface;   { 主线程持引用计数至本函数退出——防 feeder 先行
                          Dispose(Args) 把桥析构掉（类指针不计数） }
  Rd: IPipeReader;
  Wr: IPipeWriter;
  Th: TPlatformThreadHandle;
  Args: PSSEFeedArgs;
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
  Bridge := TSSEBridge.Create(Wr);
  HoldRef := Bridge;
  Wr := nil;   { 写端所有权移交桥（Finish/析构封口） }

  New(Args);
  Args^.BridgeRef := Bridge;
  Args^.Core := FCore;
  Args^.HttpReq := BuildHttpRequest(Req, Bridge);
  Args^.Bridge := Bridge;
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

  if not Bridge.WaitForHeaders(AStatus, AErr) then
  begin
    Rd := nil;   { 放弃读端：feeder 后续写入失败即丢弃 }
    Bridge := nil;
    Exit;
  end;
  { K69：装饰读侧——EOF 时可探测头后传输中断（桥引用随 reader 保活） }
  ABody := TSSEErrorReader.Create(Rd, Bridge, Bridge);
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
  Result := NewResponse(FStatus, H, FBody);
end;

end.
