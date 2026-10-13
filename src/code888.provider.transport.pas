unit code888.provider.transport;
{**
 * LLM 出站传输缝（D18 / Phase 2）：适配器只见此接口，不直连 core.http。
 * 测试注入 TMockLLMTransport；真 HTTP 可后接 IHttpClient 包装。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.io.intf,
  nextpas.core.http.intf,
  nextpas.core.http.headers,
  nextpas.core.http.client.decorator,
  nextpas.core.text.conv,
  nextpas.core.time;

const
  { SSE/整包总超时默认值单源（BuildHttpRequest 经 LLMRequestTimeoutMs 消费；
    Req.TimeoutMs > 0 则透传覆盖）。锚 codex 10min 长读窗 / 普通 30s }
  kLLMHttpTimeoutMs = 30000;
  kLLMHttpSSETimeoutMs = 600000;
  { Q-DIAL Q-T2 dial connect 预算单源（H1 ConnectTimeout；total Timeout 仍走
    上两常量；assemble DefaultLLMTransport 消费本常量，值面零变）。 }
  kLLMDialConnectTimeoutMs = 10000;

type
  { GW-T4 拨号预算形状冻结：纯记录三 timer（Connect/Timeout/SSETimeout 对应
    connect/total/SSE 总窗；total 无默认不引入 infinity；初值全同现行常量，
    provider 名仅归一不分档，行为零变）。三 timer 语义：Timeout=整包总窗
    （普通 30s）/ SSETimeout=SSE 长读窗（600s）/ ConnectTimeout=H1 连接建立窗
    （10s）；Req.TimeoutMs>0 仍透传覆盖（LLMRequestTimeoutMs 单源）。 }
  TDialBudget = record
    ConnectTimeoutMs: Int64;
    TimeoutMs: Int64;
    SSETimeoutMs: Int64;
  end;

{ GW-T4 拨号预算纯函数单源（初值全同现行 10000/30000/600000；AProviderName
  仅 LowerCase+Trim 归一，不分档——未来分档扩展点，行为冻结；纯函数零 IO）。 }
function DialBudgetFor(const AProviderName: string): TDialBudget;

type
  TLLMHttpHeader = record
    Name: string;
    Value: string;
  end;
  TLLMHttpHeaderArray = array of TLLMHttpHeader;

  TLLMHttpRequest = record
    Method: string;   { POST }
    URL: string;
    Headers: TLLMHttpHeaderArray;
    Body: string;
    ContentType: string;
    IdleTimeoutMs: Int64; { SSE idle：超此毫秒无块即终端错误；0 = 缺省常量 }
    TimeoutMs: Int64; { 总超时透传：>0 覆盖默认；0 = 按 SSE/整包默认单源 }
  end;

  TLLMHttpResponse = record
    Status: Integer;
    Body: string;
    ContentType: string;
    Headers: TLLMHttpHeaderArray; { 响应头；含 Retry-After 等 }
  end;

  ILLMTransport = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F0101}']
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
  end;

  { K63 真流式：SSE 活流出站面——实现方返回未读尽的响应体（IReader 逐块），
    调用方边读边解（底座 TSSEFeeder）。OpenSSE False = 传输层失败（AErr）；
    非 200 的状态语义由调用方处理（此时应读尽 ABody 作错误详情）。
    锚三家：codex/grok-build eventsource_stream 字节流增量解码 }
  ILLMStreamTransport = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F0163}']
    function OpenSSE(const Req: TLLMHttpRequest; out AStatus: Integer;
      out ABody: IReader; out AErr: string): Boolean;
  end;

  { K69 头后中断探测：OpenSSE 读侧 reader 可选实现（QueryInterface 探测，
    无能力 = 干净 EOF 优雅语义）。读侧见 EOF 时询问——True = 传输层在头后
    中断（断连/超时/协议错），AMsg 带因。锚 codex ApiError::Transport 上浮：
    断连必须以错误呈现，绝不静默定稿 }
  ISSEErrorAware = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F0169}']
    function TerminalError(out AMsg: string): Boolean;
  end;

  { K74 头前 Retry-After 提示探测：OpenSSE 读侧 reader 可选实现
    （QueryInterface 探测，无装饰 = -1 回退计算退避，零回归）。非 200 时
    读侧查询最近响应的 Retry-After 解析值。锚 codex err.retry_delay() 优先 /
    opencode 头链解析 / grok-build retry_after_secs }
  ISSERetryHint = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F0174}']
    function LastRetryAfterMs: Int64;
  end;
  { GW-T1：Grok x-should-retry 提示探测（沿 ISSERetryHint 同形：QueryInterface
    探测，无装饰 = -1 沿既有状态语义，零回归）。非 200 时读侧查询最近响应的
    x-should-retry 解析值（1=true / 0=false / -1=缺席他值）；泵经
    LLMGrokStatusRetryable 消费，0 即一票否决。 }
  ISSEGrokHint = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F01A1}']
    function LastShouldRetryHint: Integer;
  end;
{ GW-T1：Grok x-should-retry 值解析单源（'true'→1 / 'false'→0 /
  缺席他值→-1；大小写不敏感，前后空白容忍；纯函数零 IO）。数组版与
  IHttpHeaders 版皆经此处，不分裂。 }
function ParseGrokShouldRetryValue(const AValue: string): Integer;
{ GW-T1：Grok x-should-retry 提示解析纯函数（沿 core AgentShouldRetryHeader：
  'true'→1 / 'false'→0 / 缺席/他值→-1；大小写不敏感，前后空白容忍；
  调用方缺席沿既有状态语义，0 即一票否决。纯函数零 IO，可门测直驱）。 }
function ParseGrokShouldRetryHint(const AHeaders: TLLMHttpHeaderArray): Integer;
{ GW-T1：IHttpHeaders 直解重载（http 桥 CaptureResponseMeta 唯一调用方；
  数组版与此版皆经 ParseGrokShouldRetryValue 单源）。 }
function ParseGrokShouldRetryHint(const AHeaders: IHttpHeaders): Integer; overload;

type
  { D4 活流取消传导：OpenSSE 读侧 reader 可选实现（QueryInterface 探测，
    无能力 = 仅置完成侧取消旗，零回归）。泵 Cancel 时经本面放行在飞
    RoundTrip（core 取消令牌），防管道与 feeder 线程滞留；canned/fake
    无传输面时自然缺席。 }
  ISSECancel = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F01C4}']
    procedure CancelSSE;
  end;

  { K63：字符串内存 reader（canned 流式响应用；逐段搬运不拷贝整串） }
  TStringLLMReader = class(TInterfacedObject, IReader)
  private
    FData: string;
    FPos: Integer;
  public
    constructor Create(const AData: string);
    function Read(var ABuf; const ACount: SizeUInt): SizeUInt;
  end;

  { 记录每次请求；按队列吐出 canned 响应（对标 wiremock / codex mock transport） }
  TMockLLMTransport = class(TInterfacedObject, ILLMTransport)
  private
    FRequests: array of TLLMHttpRequest;
    FResponses: array of TLLMHttpResponse;
    FRespIndex: Integer;
  public
    constructor Create;
    procedure Clear;
    procedure EnqueueResponse(AStatus: Integer; const ABody: string;
      const AContentType: string = 'application/json');
    procedure EnqueueResponseEx(AStatus: Integer; const ABody: string;
      const AContentType: string; const AHeaders: TLLMHttpHeaderArray);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    function RequestCount: Integer;
    function GetRequest(Index: Integer): TLLMHttpRequest;
    function LastRequest: TLLMHttpRequest;
  end;

  { 单次固定响应；仍走 RoundTrip（SetScripted 的合法实现，非旁路） }
  TScriptedLLMTransport = class(TInterfacedObject, ILLMTransport)
  private
    FStatus: Integer;
    FBody: string;
    FContentType: string;
    FLastReq: TLLMHttpRequest;
    FCalled: Boolean;
  public
    constructor Create(AStatus: Integer; const ABody: string;
      const AContentType: string = 'application/json');
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    property LastRequest: TLLMHttpRequest read FLastReq;
    property Called: Boolean read FCalled;
  end;

  { 可注入时钟：门测用 TFakeLLMClock 推进时间，不 Sleep 挂死 }
  ILLMClock = interface
    ['{A7C88802-0D02-4F18-9B01-C0DE888F0102}']
    function NowMs: Int64;
  end;

  TSystemLLMClock = class(TInterfacedObject, ILLMClock)
  public
    function NowMs: Int64;
  end;

  TFakeLLMClock = class(TInterfacedObject, ILLMClock)
  private
    FNow: Int64;
  public
    constructor Create(AStartMs: Int64 = 0);
    procedure Advance(ADeltaMs: Int64);
    function NowMs: Int64;
    property Now: Int64 read FNow write FNow;
  end;

  { 延迟响应：用 FakeClock.Advance 模拟 stall（不真实 Sleep） }
  TDelayedLLMTransport = class(TInterfacedObject, ILLMTransport)
  private
    FInner: ILLMTransport;
    FFakeClock: TFakeLLMClock;
    FDelayMs: Int64;
  public
    constructor Create(const AInner: ILLMTransport; AFakeClock: TFakeLLMClock;
      ADelayMs: Int64);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
  end;

  { 对标 codex stream_idle_timeout：RoundTrip 耗时 ≥ IdleTimeoutMs → 408 idle }
  TIdleGuardLLMTransport = class(TInterfacedObject, ILLMTransport)
  private
    FInner: ILLMTransport;
    FClock: ILLMClock;
    FIdleTimeoutMs: Int64;
  public
    constructor Create(const AInner: ILLMTransport; AIdleTimeoutMs: Int64 = 30000;
      const AClock: ILLMClock = nil);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    property IdleTimeoutMs: Int64 read FIdleTimeoutMs write FIdleTimeoutMs;
    property Inner: ILLMTransport read FInner;
    property Clock: ILLMClock read FClock;
  end;

procedure AppendLLMHeader(var Arr: TLLMHttpHeaderArray; const AName, AValue: string);
function FindLLMHeader(const Arr: TLLMHttpHeaderArray; const AName: string): string;
function EmptyLLMRequest: TLLMHttpRequest;
function EmptyLLMResponse: TLLMHttpResponse;
{ 总超时解析单源：Req.TimeoutMs > 0 透传，否则按 SSE/整包默认常量 }
function LLMRequestTimeoutMs(const Req: TLLMHttpRequest; AIsSSE: Boolean): Int64;
{ K86：解析 Retry-After / retry-after-ms → 毫秒；失败返回 -1（对标
  opencode retryAfterMs）。date 形式经 core TryParseHttpDateUnix }
function ParseRetryAfterMs(const Headers: TLLMHttpHeaderArray): Int64; overload;
{ Retry-After 单入口头重载：IHttpHeaders 直解（http 桥 CaptureResponseMeta
  唯一调用方；数组版与此版皆经 ParseRetryAfterValueMs 单源） }
function ParseRetryAfterMs(const AHeaders: IHttpHeaders): Int64; overload;
{ K74→K86：单头值解析——ms 键直读、秒键 ×1000；负值归 0；非数转
  IMF-fix HTTP-date（过期归 0 立即重试）；两者皆败返回 -1 不臆造 }
function ParseRetryAfterValueMs(const AKey, AValue: string): Int64;
{ 白名单谓词（RateHeadersToPairs 单源；可直测）。 }
function RateHeaderIsDetail(const AName: string): Boolean;
{ Q-series Q-T3：RateLimit 明细摘取单源（`TLLMHttpResponse.Headers` →
  `name=value` 数组，供 `TRuntimeRetry.AppendRetryEventDetail` 的 `rl_*` 载荷；
  request 侧贯通记后继 Q-T5b）。白名单：IETF RateLimit 三件
  （ratelimit-limit/remaining/reset）+ X-RateLimit 三件
  （x-ratelimit-limit/remaining/reset）+ retry-after/retry-after-ms；
  大小写不敏感，输出名一律小写；同名取首个（确定性）；空名跳过，
  空值保留 `name=` 形；无命中即空数组。纯函数零 IO。 }
function RateHeadersToPairs(const AHeaders: TLLMHttpHeaderArray
  ): specialize TArray<string>;

implementation

procedure AppendLLMHeader(var Arr: TLLMHttpHeaderArray; const AName, AValue: string);
var
  N: Integer;
begin
  N := Length(Arr);
  SetLength(Arr, N + 1);
  Arr[N].Name := AName;
  Arr[N].Value := AValue;
end;

function FindLLMHeader(const Arr: TLLMHttpHeaderArray; const AName: string): string;
var
  I: Integer;
  Key: string;
begin
  Result := '';
  Key := LowerCase(AName);
  for I := 0 to High(Arr) do
    if LowerCase(Arr[I].Name) = Key then
      Exit(Arr[I].Value);
end;

function EmptyLLMRequest: TLLMHttpRequest;
begin
  Result.Method := '';
  Result.URL := '';
  Result.Headers := nil;
  Result.Body := '';
  Result.ContentType := '';
  Result.IdleTimeoutMs := 0;
  Result.TimeoutMs := 0;
end;

function EmptyLLMResponse: TLLMHttpResponse;
begin
  Result.Status := 0;
  Result.Body := '';
  Result.ContentType := '';
  Result.Headers := nil;
end;

function DialBudgetFor(const AProviderName: string): TDialBudget;
var
  N: string;
begin
  { GW-T4：初值全同现行常量（行为冻结）；名仅归一不分档。 }
  N := LowerCase(Trim(AProviderName));
  if N = '' then
    N := 'default';
  Result.ConnectTimeoutMs := kLLMDialConnectTimeoutMs;
  Result.TimeoutMs := kLLMHttpTimeoutMs;
  Result.SSETimeoutMs := kLLMHttpSSETimeoutMs;
end;

function ParseRetryAfterValueMs(const AKey, AValue: string): Int64;
var
  Sec, U, NowU: Int64;
  Code: Integer;
begin
  Result := -1;
  if AValue = '' then
    Exit;
  Val(AValue, Sec, Code);
  if Code <> 0 then
  begin
    { K86：非数 → IMF-fix HTTP-date（K74「date 形式 v1 不做」缺口清偿，
      经 core TryParseHttpDateUnix 纯函数）。过期归 0=立即重试（与 core
      TryHttpParseRetryAfterMs 同语义）；未来差值毫秒（帽在 K75 层）。
      仅秒键生效——retry-after-ms 键的 date 形式非 HTTP 标准，不臆造 }
    if (LowerCase(AKey) = 'retry-after') and
       TryParseHttpDateUnix(AValue, U) then
    begin
      NowU := DateTimeToUnix(DateTimeUtcNow);
      if U - NowU < 0 then
        Exit(0);
      Result := (U - NowU) * 1000;
    end;
    Exit;
  end;
  if Sec < 0 then
    Sec := 0;
  if LowerCase(AKey) = 'retry-after-ms' then
    Result := Sec
  else
    Result := Sec * 1000;   { HTTP Retry-After 秒 → 毫秒 }
end;

function ParseRetryAfterMs(const Headers: TLLMHttpHeaderArray): Int64;
begin
  { 优先 retry-after-ms（毫秒）；ms 值缺失/非数时回退 retry-after 秒 }
  Result := ParseRetryAfterValueMs('retry-after-ms',
    FindLLMHeader(Headers, 'retry-after-ms'));
  if Result >= 0 then
    Exit;
  Result := ParseRetryAfterValueMs('retry-after',
    FindLLMHeader(Headers, 'retry-after'));
end;

function ParseRetryAfterMs(const AHeaders: IHttpHeaders): Int64;
begin
  Result := -1;
  if AHeaders = nil then
    Exit;
  Result := ParseRetryAfterValueMs('retry-after-ms',
    AHeaders.Get('retry-after-ms'));
  if Result >= 0 then
    Exit;
  Result := ParseRetryAfterValueMs('retry-after',
    AHeaders.Get('retry-after'));
end;

function ParseGrokShouldRetryValue(const AValue: string): Integer;
var
  S: string;
begin
  { GW-T1 单源：沿 core AgentShouldRetryHeader（缺席/他值→-1；'true'→1；'false'→0）。 }
  S := LowerCase(Trim(AValue));
  if S = '' then
    Exit(-1);
  if S = 'true' then
    Exit(1);
  if S = 'false' then
    Exit(0);
  Result := -1;
end;

function ParseGrokShouldRetryHint(const AHeaders: TLLMHttpHeaderArray): Integer;
begin
  Result := ParseGrokShouldRetryValue(FindLLMHeader(AHeaders, 'x-should-retry'));
end;

function ParseGrokShouldRetryHint(const AHeaders: IHttpHeaders): Integer;
begin
  Result := -1;
  if AHeaders = nil then
    Exit;
  Result := ParseGrokShouldRetryValue(AHeaders.Get('x-should-retry'));
end;

function RateHeaderIsDetail(const AName: string): Boolean;
var
  L: string;
begin
  L := LowerCase(AName);
  Result := (L = 'ratelimit-limit') or (L = 'ratelimit-remaining') or
    (L = 'ratelimit-reset') or (L = 'x-ratelimit-limit') or
    (L = 'x-ratelimit-remaining') or (L = 'x-ratelimit-reset') or
    (L = 'retry-after') or (L = 'retry-after-ms');
end;

function RateHeadersToPairs(const AHeaders: TLLMHttpHeaderArray
  ): specialize TArray<string>;
var
  I, J: Integer;
  LName, Pair: string;
  Seen: array of string;
  Dup: Boolean;
begin
  Result := nil;
  Seen := nil;
  for I := 0 to High(AHeaders) do
  begin
    LName := LowerCase(Trim(AHeaders[I].Name));
    if (LName = '') or (not RateHeaderIsDetail(LName)) then
      Continue;
    Dup := False;
    for J := 0 to High(Seen) do
      if Seen[J] = LName then
      begin
        Dup := True;
        Break;
      end;
    if Dup then
      Continue;
    SetLength(Seen, Length(Seen) + 1);
    Seen[High(Seen)] := LName;
    Pair := LName + '=' + AHeaders[I].Value;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Pair;
  end;
end;

function LLMRequestTimeoutMs(const Req: TLLMHttpRequest; AIsSSE: Boolean): Int64;
begin
  if Req.TimeoutMs > 0 then
    Exit(Req.TimeoutMs);
  if AIsSSE then
    Exit(kLLMHttpSSETimeoutMs);
  Result := kLLMHttpTimeoutMs;
end;

{ K63:TStringLLMReader —— canned SSE 的活读背板；Read 返回 0 = EOF }
constructor TStringLLMReader.Create(const AData: string);
begin
  inherited Create;
  FData := AData;
  FPos := 1; { Pascal 字符串 1 基 }
end;

function TStringLLMReader.Read(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  Remaining: Integer;
  Take: Integer;
begin
  Result := 0;
  Remaining := Length(FData) - FPos + 1;
  if Remaining <= 0 then
    Exit;
  if SizeUInt(Remaining) <= ACount then
    Take := Remaining
  else
    Take := Integer(ACount);
  Move(FData[FPos], ABuf, Take);
  Inc(FPos, Take);
  Result := SizeUInt(Take);
end;

constructor TMockLLMTransport.Create;
begin
  inherited Create;
  FRespIndex := 0;
  FRequests := nil;
  FResponses := nil;
end;

procedure TMockLLMTransport.Clear;
begin
  FRequests := nil;
  FResponses := nil;
  FRespIndex := 0;
end;

procedure TMockLLMTransport.EnqueueResponse(AStatus: Integer; const ABody: string;
  const AContentType: string);
begin
  EnqueueResponseEx(AStatus, ABody, AContentType, nil);
end;

procedure TMockLLMTransport.EnqueueResponseEx(AStatus: Integer; const ABody: string;
  const AContentType: string; const AHeaders: TLLMHttpHeaderArray);
var
  N: Integer;
  R: TLLMHttpResponse;
begin
  R.Status := AStatus;
  R.Body := ABody;
  R.ContentType := AContentType;
  R.Headers := AHeaders;
  N := Length(FResponses);
  SetLength(FResponses, N + 1);
  FResponses[N] := R;
end;

function TMockLLMTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
var
  N: Integer;
begin
  N := Length(FRequests);
  SetLength(FRequests, N + 1);
  FRequests[N] := Req;
  if FRespIndex > High(FResponses) then
  begin
    Result := EmptyLLMResponse;
    Result.Status := 500;
    Result.Body := 'mock transport: no enqueued response';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  Result := FResponses[FRespIndex];
  Inc(FRespIndex);
end;

function TMockLLMTransport.RequestCount: Integer;
begin
  Result := Length(FRequests);
end;

function TMockLLMTransport.GetRequest(Index: Integer): TLLMHttpRequest;
begin
  Result := FRequests[Index];
end;

function TMockLLMTransport.LastRequest: TLLMHttpRequest;
begin
  if Length(FRequests) = 0 then
    Result := EmptyLLMRequest
  else
    Result := FRequests[High(FRequests)];
end;

constructor TScriptedLLMTransport.Create(AStatus: Integer; const ABody: string;
  const AContentType: string);
begin
  inherited Create;
  FStatus := AStatus;
  FBody := ABody;
  FContentType := AContentType;
  FLastReq := EmptyLLMRequest;
  FCalled := False;
end;

function TScriptedLLMTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  FLastReq := Req;
  FCalled := True;
  Result := EmptyLLMResponse;
  Result.Status := FStatus;
  Result.Body := FBody;
  Result.ContentType := FContentType;
end;

function TSystemLLMClock.NowMs: Int64;
begin
  Result := Int64(GetTickCount64);
end;

constructor TFakeLLMClock.Create(AStartMs: Int64);
begin
  inherited Create;
  FNow := AStartMs;
end;

procedure TFakeLLMClock.Advance(ADeltaMs: Int64);
begin
  Inc(FNow, ADeltaMs);
end;

function TFakeLLMClock.NowMs: Int64;
begin
  Result := FNow;
end;

constructor TDelayedLLMTransport.Create(const AInner: ILLMTransport;
  AFakeClock: TFakeLLMClock; ADelayMs: Int64);
begin
  inherited Create;
  FInner := AInner;
  FFakeClock := AFakeClock;
  FDelayMs := ADelayMs;
end;

function TDelayedLLMTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  { 模拟 stall：推进可注入时钟，不真实 Sleep }
  if (FFakeClock <> nil) and (FDelayMs > 0) then
    FFakeClock.Advance(FDelayMs);
  if FInner = nil then
  begin
    Result := EmptyLLMResponse;
    Result.Status := 500;
    Result.Body := 'delayed transport: no inner';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  Result := FInner.RoundTrip(Req);
end;

constructor TIdleGuardLLMTransport.Create(const AInner: ILLMTransport;
  AIdleTimeoutMs: Int64; const AClock: ILLMClock);
begin
  inherited Create;
  FInner := AInner;
  FIdleTimeoutMs := AIdleTimeoutMs;
  if AClock <> nil then
    FClock := AClock
  else
    FClock := TSystemLLMClock.Create;
end;

function TIdleGuardLLMTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
var
  T0, Elapsed: Int64;
begin
  if FInner = nil then
  begin
    Result := EmptyLLMResponse;
    Result.Status := 500;
    Result.Body := 'idle guard: no inner transport';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  T0 := FClock.NowMs;
  Result := FInner.RoundTrip(Req);
  Elapsed := FClock.NowMs - T0;
  if Elapsed < 0 then
    Elapsed := 0;
  { 对标 codex stream_idle_timeout：整包等待无进展超过预算 → 408 }
  if (FIdleTimeoutMs > 0) and (Elapsed >= FIdleTimeoutMs) then
  begin
    Result.Status := 408;
    Result.Body := 'stream_idle_timeout after ' + IntToStr(Elapsed) +
      'ms (budget ' + IntToStr(FIdleTimeoutMs) + 'ms)';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  { 空 SSE 体亦视为无帧进展 }
  if (FIdleTimeoutMs > 0) and (Result.Status = 200) and (Result.Body = '') and
    (Pos('event-stream', LowerCase(Result.ContentType)) > 0) then
  begin
    Result.Status := 408;
    Result.Body := 'stream_idle_timeout: empty SSE body (no frames)';
    Result.ContentType := 'text/plain';
  end;
end;

end.
