{**
 * tools/fetch — K3-2 联网取数工具（FetchUrl，pcNet 串行只读）。
 * 输入 {url, max_bytes?, timeout_ms?}；裁决经 runtime StrategyNet
 *（deny→allowlist→档位底线，空表即拒）+ 本工具入口门二次复核
 *（defense in depth：直调 Invoke 亦拒）。入口门不自建 allowlist：
 * 复核面（NetAllowlist/NetDenylist/NetProfile）由调用方经 TToolContext
 * 携带（生产由 runtime InjectToolContextPerTool 从 TPermissionContext +
 * fetch 配置帽盖章），本门只做“解析 + 复用 FetchUrlAllowed 三道闸”；
 * 上下文无复核面（空表）即拒，不存在测试后门。
 * 超时/字节按“显式输入 > 上下文配置 > 内置缺省”解析（Resolve* 纯函数）。
 * 传输经 nextpas.core.http（唯一收敛；check-modules 白名单仅本单元）；
 * 截断复用 tools.truncate 单源（MAX_TOOL_OUTPUT_BYTES 帽内再裁 max_bytes）；
 * 取消经 TToolContext.Cancel（B65 通道，nil=旧语义）。
 * 对照 opencode fetch 单工具形；拒云 relay/self-host 前缀等服务端形态。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

unit code888.tools.fetch;

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.http,
  nextpas.core.http.base,
  nextpas.core.http.intf,      { M9：IHttpRequest/IHttpResponse（有界读） }
  nextpas.core.http.message,   { M9：THttpRequest }
  nextpas.core.http.headers,   { M9：NewHttpHeaders }
  nextpas.core.http.client.helpers, { M9：HttpReadResponseBodyStringMax }
  nextpas.core.net,
  code888.protocol,
  code888.tools.base,
  code888.workspace.permission;

const
  { 工具名单源在 tools.base；本地别名保留旧调用点。 }
  TOOL_FETCHURL = code888.tools.base.TOOL_FETCHURL;

  kFetchMaxBytesCap = 1048576;    { max_bytes 钳制上限 1 MiB（防内存风暴） }
  { 超时/字节缺省：调用方显式 max_bytes/timeout_ms 优先；缺省由
    ResolveFetchTimeoutMs/ClampFetchBytes 按“显式 > 配置 > 内置缺省”解析，
    配置键见 tools CONTRACT（tools.fetch_timeout_ms/max_bytes）。 }
  kFetchTimeoutDefaultMs = 30000; { 内置缺省 30s }
  kFetchTimeoutMaxMs = 120000;    { 上限 120s（Exec 默认超时同量级） }
  kFetchEmptyUrlText = 'url must be a non-empty string';
  kFetchBadHostText = 'url host unparseable or scheme must be http/https';
  kFetchDeniedText = 'endpoint denied by denylist (configure tools.net_denied_domains)';
  kFetchReadOnlyText = 'fetch refused under read-only profile';
  kFetchNotAllowedText = 'endpoint not allowed (empty allowlist; configure tools.net_allowed_domains)';
  { R931 SSRF DNS 后验文面单源：非公网解析 / 解析失败两腿；真机失败必须
    具名归因，不能只说 fetch failed。 }
  kFetchSsrfResolvedText =
    'endpoint resolves to a non-public address (SSRF guard)';
  kFetchDnsFailedText =
    'endpoint host could not be resolved (SSRF guard)';
  { 重定向预算：与 core.http 缺省同值 10；策略侧再钉一次，避免默认漂移。 }
  kFetchRedirectMax = 10;
function FetchEmptyUrlText: string;
function FetchBadHostText: string;
function FetchDeniedText: string;
function FetchReadOnlyText: string;
function FetchNotAllowedText: string;
function FetchSsrfResolvedText: string;
function FetchDnsFailedText: string;

{ R818 回环字面量单源（本单元 `'127.'`/`'::1'`/`'::ffff:127.0.0.1'` 两腿手写：
  FetchIsExplicitLocalHost + FetchResolvedIsLoopback（SSRF 显式门 + 解析后验门），
  改词须两改；此处叶常量唯一文本环，两腿同词消费，门测同词钉住）。 }
const
  kFetchLoopbackV4Prefix = '127.';
  kFetchLoopbackV6 = '::1';
  kFetchLoopbackV6Mapped = '::ffff:127.0.0.1';

type
  { 传输端口（实传=core.http；测试=fake）。Send 语义：GET url 取全文。 }
  IFetchTransport = interface
    ['{F37C2E10-6E88-4A2B-9C31-888F37C20001}']
    { M9（2026-11-26 全仓审查）：**上限必须下推到传输层**。
      旧签名只有 (Url, Timeout)，实现 `HttpGetString` 内部按 `Max=0` 不限读
      ⇒ 恶意/误配 URL 返回数 GB 会**整段驻留内存**，事后 `Length(Body) > MaxB`
      只是裁剪、对内存零约束（`kFetchMaxBytesCap` 注释称「防内存风暴」并不成立）。
      现加 AMaxBytes：传输层有界读，超限即截断（返回 <= AMaxBytes 字节）。
      AMaxBytes<=0 表示不限（仅门测/兼容用；生产恒传正值）。 }
    function Get(const AUrl: string; ATimeoutMs: Int64; AMaxBytes: Int64;
      out ABody: string; out Err: string): Boolean;
  end;

  TFetchTransportFactory = function: IFetchTransport;

  { R931：DNS 解析注入缝。生产不设置（默认 core NetResolveAll）；
    测试设确定性桩以覆盖「公网名解析到私网」而无需真实 DNS。
    返回 False = 解析失败；空数组同样按失败处理（fail-closed）。 }
  TFetchResolver = function(const AHost: string;
    out AIPs: TStringArray): Boolean;

{ 设置/清除解析桩；nil = 恢复 core NetResolveAll。 }
procedure SetFetchResolver(AResolver: TFetchResolver);

{ R931：重定向每跳准入（core.http THttpRedirectPolicy 实现）。
  只跟随同 host（精确相等）且不降级 https→http 的目标；目标 host 每跳
  重跑 DNS 后验（公网名解析到内网/解析失败/字面量内网一律 rdStop）。
  跨 host 不自动跟随：调用方看到 3xx 失败，而不是被带到未过 allowlist
  的另一台主机。策略绝不抛异常（core 契约：抛异常中止为 hekRedirect）。 }
function FetchRedirectPolicy(const AMethod: string;
  const AUrl, ARedirectUrl: string; const AStatus: THttpStatus;
  const ARedirectCount: Int32): THttpRedirectDecision;

{ 窄主路（P1-B2：Net 切片；const 引用零拷贝）。旧 TToolContext 重载仅
  deprecated 转发一轮（经 NetCtxFromToolCtx），下一轮删除。 }
function ToolFetchUrl(const ACtx: TNetCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
function ToolFetchUrl(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
  deprecated 'use ToolFetchUrl(TNetCtx) narrow slice (via NetCtxFromToolCtx)';

{ K2.1: 旧名保留一行转发（语义见 shared.jsonscalar） }
function NumField(const AInput: TJsonValue; const AName: string;
  ADefault: Int64): Int64;

{ 纯逻辑（直测；无 IO/网络）：
  ClampFetchBytes 缺省回 MAX_TOOL_OUTPUT_BYTES；超 cap 钳 cap；
  ClampFetchTimeoutMs 缺省 30s；超上限钳上限；<=0 视为缺省。 }
function ClampFetchBytes(ARequested: Int64): Int64;
function ClampFetchTimeoutMs(ARequested: Int64): Int64;
{ 配置→调用解析：“显式 > 配置 > 内置缺省”；配置<=0 视为未配。 }
function ResolveFetchTimeoutMs(AExplicitMs, AConfiguredMs: Int64): Int64;
function ResolveFetchMaxBytes(AExplicit, AConfigured: Int64): Int64;
{ 入口门：空/非法 URL、非法 scheme 一律 False；三道闸复用
  FetchUrlAllowed（deny→档位→allowlist），复核面来自 ACtx 携带
  （无复核面=空表即拒）。具名理由见 Err。
  窄主路为 TNetCtx；旧 TToolContext 重载仅 deprecated 转发。 }
function FetchGateCheck(const AUrl: string; const ACtx: TNetCtx;
  out Err: string): Boolean; overload;
function FetchGateCheck(const AUrl: string; const ACtx: TToolContext;
  out Err: string): Boolean; overload;
  deprecated 'use FetchGateCheck(TNetCtx) narrow slice (via NetCtxFromToolCtx)';

{ 测试注入：nil=恢复默认 core.http 实传。
  另见测试侧 GFetchFakeObj：接口引用须由调用方另持对象引用，否则 factory
  返回的临时接口在 Get 前释放（TInterfacedObject 引用计数），见 K3 门测修。 }
procedure SetFetchTransportFactory(AFactory: TFetchTransportFactory);

{ K12 close: 域控原子归一 + SSRF DNS 后验 + TTL 缓存 + 溢出分流。
  纯函数无 IO/网络，fail-closed；DNS 解析由传输面经 core 面完成，此处仅对
  已解析 IP 做后验。对照 grok-build web_fetch domain.rs/ssrf.rs/cache.rs/overflow.rs。 }
function FetchNormalizeDomain(const ARaw: string): string;
function FetchDomainsNormalizeAtomic(const AAllowed, AExcluded: TStringArray;
  out ANormAllowed, ANormExcluded: TStringArray): Boolean;
{ 显式本地主机：localhost / 127/8 字面量 / ::1（去括号/尾点/zone；其余 False）。 }
function FetchIsExplicitLocalHost(const AHost: string): Boolean;
{ 回环字面量：127/8 或 ::1（含映射形 ::ffff:127.x）；其余 False。 }
function FetchResolvedIsLoopback(const AIP: string): Boolean;
{ DNS 后验：字面量快拒 + 解析后验双门；无解析 IP 即拒；allow_local 仅放显式回环。 }
function FetchDnsPostcheckAllows(const AHost: string;
  const AResolvedIPs: array of string; AAllowLocal: Boolean): Boolean;
{ TTL 缓存：仅完整内联文本可缓存，截断/产物永不缓存；时间外置毫秒。 }
type
  TFetchCacheEntry = record
    Url: string;
    Body: string;
    InsertedMs: Int64;
  end;
  TFetchCache = record
    Entries: array of TFetchCacheEntry;
    TTLMs: Int64;
    MaxEntries: Integer;
  end;
const
  kFetchCacheTTLMs = 60000;
  kFetchCacheMaxEntries = 32;
function FetchCacheInit(ATTLSec, AMaxEntries: Integer): TFetchCache;
function FetchCacheShouldCache(AWasTruncated, AHasArtifact: Boolean): Boolean;
procedure FetchCachePut(var ACache: TFetchCache; const AUrl, ABody: string;
  AWasTruncated, AHasArtifact: Boolean; ANowMs: Int64);
function FetchCacheGet(const ACache: TFetchCache; const AUrl: string;
  ANowMs: Int64; out ABody: string): Boolean;
{ 溢出分流：截断或超内联预算即落产物；否则内联。 }
function FetchOverflowToArtifact(ABodyBytes, AInlineBudget: Integer;
  AWasTruncated: Boolean): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.text.conv,
  code888.shared.jsonscalar,
  code888.tools.errors,
  code888.tools.truncate;

type
  TCoreHttpFetchTransport = class(TInterfacedObject, IFetchTransport)
  public
    function Get(const AUrl: string; ATimeoutMs: Int64; AMaxBytes: Int64;
      out ABody: string; out Err: string): Boolean;
  end;

var
  GFetchFactory: TFetchTransportFactory = nil;
  GFetchResolver: TFetchResolver = nil;

function DefaultFetchTransport: IFetchTransport;
begin
  Result := TCoreHttpFetchTransport.Create;
end;

procedure SetFetchTransportFactory(AFactory: TFetchTransportFactory);
begin
  GFetchFactory := AFactory;
end;

procedure SetFetchResolver(AResolver: TFetchResolver);
begin
  GFetchResolver := AResolver;
end;

{ 生产解析：core net facade（平台 getaddrinfo / 字面量短路）。
  异常与空结果都收敛 False，调用方按 fail-closed 拒。 }
function DefaultFetchResolve(const AHost: string;
  out AIPs: TStringArray): Boolean;
var
  Addrs: specialize TArray<TNetAddress>;
  I: Integer;
begin
  AIPs := nil;
  try
    Addrs := NetResolveAll(AHost);
  except
    on E: TObject do
      Exit(False);
  end;
  for I := 0 to High(Addrs) do
  begin
    SetLength(AIPs, System.Length(AIPs) + 1);
    AIPs[High(AIPs)] := Addrs[I].IP;
  end;
  Result := System.Length(AIPs) > 0;
end;

{ R931：工具入口的 DNS 后验（无 allow_local 通路，恒 False = fail-closed）。
  字面量内网不解析直接拒（快拒先于 DNS）；具名主机解析后复用
  FetchDnsPostcheckAllows 单源。 }
function FetchHostDnsAllows(const AHost: string; out Err: string): Boolean;
var
  IPs: TStringArray;
  R: TFetchResolver;
begin
  Err := '';
  if Trim(AHost) = '' then
  begin
    Err := kFetchDnsFailedText;
    Exit(False);
  end;
  if NetHostIsLiteralIntranet(AHost) then
  begin
    Err := kFetchSsrfResolvedText;
    Exit(False);
  end;
  R := GFetchResolver;
  if not Assigned(R) then
    R := @DefaultFetchResolve;
  if not R(AHost, IPs) then
  begin
    Err := kFetchDnsFailedText;
    Exit(False);
  end;
  if not FetchDnsPostcheckAllows(AHost, IPs, False) then
  begin
    Err := kFetchSsrfResolvedText;
    Exit(False);
  end;
  Result := True;
end;

function FetchRedirectPolicy(const AMethod: string;
  const AUrl, ARedirectUrl: string; const AStatus: THttpStatus;
  const ARedirectCount: Int32): THttpRedirectDecision;
var
  FromEp, ToEp: TNetEndpoint;
  FromHost, ToHost, DnsErr: string;
begin
  { fail-closed 默认：任何解析/判定异常都不跟随。 }
  Result := rdStop;
  try
    if ARedirectCount >= kFetchRedirectMax then
      Exit;
    FromEp := FetchHostFromUrl(AUrl);
    ToEp := FetchHostFromUrl(ARedirectUrl);
    if (FromEp.Host = '') or (ToEp.Host = '') then
      Exit;
    FromHost := LowerCase(Trim(FromEp.Host));
    ToHost := LowerCase(Trim(ToEp.Host));
    { 精确同 host：不剥 www、不按父域收敛——不同 DNS 标签各自有 A 记录。 }
    if ToHost <> FromHost then
      Exit;
    { 不允许 https→http 降级；http→https 升级放行。 }
    if (LowerCase(FromEp.Scheme) = 'https') and
      (LowerCase(ToEp.Scheme) <> 'https') then
      Exit;
    { 每跳重跑 DNS 后验：首跳通过后改指内网同样停（部分 TOCTOU 缓解，
      与 grok 每跳 check_ssrf 同义）。 }
    if not FetchHostDnsAllows(ToHost, DnsErr) then
      Exit;
    Result := rdFollow;
  except
    Result := rdStop;
  end;
end;
function FetchEmptyUrlText: string;
begin
  Result := kFetchEmptyUrlText;
end;
function FetchBadHostText: string;
begin
  Result := kFetchBadHostText;
end;
function FetchDeniedText: string;
begin
  Result := kFetchDeniedText;
end;
function FetchReadOnlyText: string;
begin
  Result := kFetchReadOnlyText;
end;
function FetchNotAllowedText: string;
begin
  Result := kFetchNotAllowedText;
end;
function FetchSsrfResolvedText: string;
begin
  Result := kFetchSsrfResolvedText;
end;
function FetchDnsFailedText: string;
begin
  Result := kFetchDnsFailedText;
end;

function ActiveTransport: IFetchTransport;
begin
  if Assigned(GFetchFactory) then
    Result := GFetchFactory()
  else
    Result := DefaultFetchTransport;
end;

function TCoreHttpFetchTransport.Get(const AUrl: string; ATimeoutMs: Int64;
  AMaxBytes: Int64; out ABody: string; out Err: string): Boolean;
var
  Client: IHttpClient;
  LResp: IHttpResponse;
  LReq: IHttpRequest;
begin
  ABody := '';
  Err := '';
  try
    { R931：重定向不再交给 core 隐式跟随——策略逐跳复核（同 host + 不降级
      + DNS 后验）；跨 host 一律 rdStop，3xx 由 HttpEnsureSuccess 具名失败。
      否则 allowlist/SSRF 只保护首跳，302 可把请求带到任意主机。 }
    Client := NewHttpClient.WithTimeout(ATimeoutMs)
      .WithMaxRedirects(kFetchRedirectMax)
      .WithRedirectPolicy(@FetchRedirectPolicy);
    { M9：**有界读**。此前用 HttpGetString（内部 Max=0 不限），恶意/误配 URL
      返回数 GB 会整段驻留内存；现改为 Send + HttpReadResponseBodyStringMax，
      上限 +1 以便调用方判断是否被截断。HttpGetString 的其余语义（GET、
      HttpEnsureSuccess、异常释放响应体）在此逐条复刻。 }
    LReq := THttpRequest.Create(hmGet, TUrl.Parse(AUrl), hvHttp11,
      NewHttpHeaders, nil, 0);
    LResp := Client.Send(LReq);
    try
      HttpEnsureSuccess(LResp, 'GET', AUrl);
      if AMaxBytes > 0 then
        ABody := HttpReadResponseBodyStringMax(LResp, AMaxBytes + 1)
      else
        ABody := HttpReadResponseBodyString(LResp);
    except
      HttpReleaseResponseBody(LResp);
      raise;
    end;
    Result := True;
  except
    on E: EHttpError do
    begin
      Err := E.Message;
      Result := False;
    end;
    on E: ECore do
    begin
      Err := E.Message;
      Result := False;
    end;
    on E: ENextPasError do
    begin
      Err := E.Message;
      Result := False;
    end;
    on E: TObject do
    begin
      Err := CurrentExceptionMessage;
      Result := False;
    end;
  end;
end;

function ClampFetchBytes(ARequested: Int64): Int64;
begin
  if ARequested <= 0 then
    Result := MAX_TOOL_OUTPUT_BYTES
  else if ARequested > kFetchMaxBytesCap then
    Result := kFetchMaxBytesCap
  else
    Result := ARequested;
end;

function ClampFetchTimeoutMs(ARequested: Int64): Int64;
begin
  if ARequested <= 0 then
    Result := kFetchTimeoutDefaultMs
  else if ARequested > kFetchTimeoutMaxMs then
    Result := kFetchTimeoutMaxMs
  else
    Result := ARequested;
end;

function ResolveFetchTimeoutMs(AExplicitMs, AConfiguredMs: Int64): Int64;
begin
  if AExplicitMs > 0 then
    Result := ClampFetchTimeoutMs(AExplicitMs)
  else if AConfiguredMs > 0 then
    Result := ClampFetchTimeoutMs(AConfiguredMs)
  else
    Result := kFetchTimeoutDefaultMs;
end;

function ResolveFetchMaxBytes(AExplicit, AConfigured: Int64): Int64;
begin
  if AExplicit > 0 then
    Result := ClampFetchBytes(AExplicit)
  else if AConfigured > 0 then
    Result := ClampFetchBytes(AConfigured)
  else
    Result := MAX_TOOL_OUTPUT_BYTES;
end;

function NumField(const AInput: TJsonValue; const AName: string;
  ADefault: Int64): Int64;
begin
  { K2.1: 单源委托（旧名保留转发一版本） }
  Result := JsonScalarInt(AInput, AName, ADefault);
end;

function FetchGateCheck(const AUrl: string; const ACtx: TNetCtx;
  out Err: string): Boolean; overload;
var
  Ep: TNetEndpoint;
  PermCtx: TPermissionContext;
  I: Integer;
begin
  Err := '';
  if Trim(AUrl) = '' then
  begin
    Err := FetchEmptyUrlText;
    Exit(False);
  end;
  Ep := FetchHostFromUrl(AUrl);
  if Ep.Host = '' then
  begin
    Err := FetchBadHostText;
    Exit(False);
  end;
  { 三道闸复用 FetchUrlAllowed（deny→档位→allowlist），复核面由 ACtx 携带
    （生产经 runtime Decide 上下文盖章）；ACtx 无复核面=空表即拒。
    拒因按同一顺序具名（匹配原语同源，无逻辑分叉）。 }
  PermCtx := DefaultPermissionContext;
  PermCtx.Profile := ACtx.NetProfile;
  PermCtx.NetAllowlist := Copy(ACtx.NetAllowlist, 0, Length(ACtx.NetAllowlist));
  PermCtx.NetDenylist := Copy(ACtx.NetDenylist, 0, Length(ACtx.NetDenylist));
  if FetchUrlAllowed(AUrl, PermCtx) then
    Exit(True);
  for I := 0 to High(PermCtx.NetDenylist) do
    if NetEndpointMatchesEntry(Ep, PermCtx.NetDenylist[I]) then
    begin
      Err := FetchDeniedText;
      Exit(False);
    end;
  if PermCtx.Profile = ppReadOnly then
  begin
    Err := FetchReadOnlyText;
    Exit(False);
  end;
  Err := FetchNotAllowedText;
  Result := False;
end;

function FetchGateCheck(const AUrl: string; const ACtx: TToolContext;
  out Err: string): Boolean; overload;
var
  LNet: TNetCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LNet := NetCtxFromToolCtx(ACtx);
  Result := FetchGateCheck(AUrl, LNet, Err);
end;

function ToolFetchUrl(const ACtx: TNetCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  Url, Body, Err, GateErr: string;
  MaxB, Timeout: Int64;
  Transport: IFetchTransport;
  Res: TToolResult;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      ToolInputMustBeObjectText);
    Exit(False);
  end;
  if not AInput.ObjectGet('url').IsValid then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      'url must be a non-empty string');
    Exit(False);
  end;
  Url := AInput.ObjectGet('url').AsStr.ToString;
  if not FetchGateCheck(Url, ACtx, GateErr) then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      GateErr);
    Exit(False);
  end;
  { R931：allowlist 通过不等于可安全连接——公网名可解析到 10/8/127/169.254
    等内网（SSRF/DNS rebinding）。入口在传输前做解析后验，fail-closed；
    无 allow_local 通路（显式回环也拒），需要本地抓取时另行设计显式配置。 }
  if not FetchHostDnsAllows(FetchHostFromUrl(Url).Host, GateErr) then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      GateErr);
    Exit(False);
  end;
  MaxB := ResolveFetchMaxBytes(NumField(AInput, 'max_bytes', 0),
    ACtx.FetchMaxBytes);
  Timeout := ResolveFetchTimeoutMs(NumField(AInput, 'timeout_ms', 0),
    ACtx.FetchTimeoutMs);
  { K3-3 配置通道：“显式输入 > 上下文配置 > 内置缺省”（Resolve* 纯函数）；
    上下文配置由 runtime InjectToolContextPerTool 从
    tools.fetch_timeout_ms/max_bytes 盖章（config schema 校验坏值退出 3，
    M9/M11 语义）。本工具输入面保持显式优先。 }
  { 取消：nil=无取消源走旧语义；非 nil 已取消即拒（执行中取消由传输超时兜底；
    同步 Get 无中途 Kill 通道——对照 ToolExec 的 TCommand 取消通道，
    fetch 为只读短请求，超时即取消语义，见 CONTRACT 边界） }
  if (ACtx.Cancel <> nil) and ACtx.Cancel.IsCancelled then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      'cancelled before fetch');
    Exit(False);
  end;
  Transport := ActiveTransport;
  { M9：上限下推到传输层（MaxB 是已钳制的有效值；传输层返回 <= MaxB+1，
    下方仍按 MaxB 裁剪并落 marker——两道一起保证内存有界且语义不变）。 }
  if not Transport.Get(Url, Timeout, MaxB, Body, Err) then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      'fetch failed: ' + Err);
    Exit(False);
  end;
  { 截断：先裁 max_bytes（防内存风暴），再过 S4 全局帽单源。
    max_bytes 触发的 marker 必须在 TruncateToolResult 之前落定——全局帽
    只在超 MAX_TOOL_OUTPUT_BYTES（64KiB）时改写，200B 级用例 marker 原样保留（见 K3 门测）。 }
  if Length(Body) > MaxB then
  begin
    SetLength(Body, MaxB);
    Body := Body + #10 + '...[truncated: max_bytes reached]';
  end;
  Res := MakeToolResultOkText('', Body);
  TruncateToolResult(Res);
  AResult := Res;
  Result := True;
end;

function ToolFetchUrl(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean; overload;
var
  LNet: TNetCtx;
begin
  { 旧入口一轮 deprecated 转发（零拷贝投影后走窄主路；语义恒等） }
  LNet := NetCtxFromToolCtx(ACtx);
  Result := ToolFetchUrl(LNet, AInput, AResult);
end;

{ ---- K12 close 纯函数 ---- }

function FetchNormalizeDomain(const ARaw: string): string;
var
  S: string;
begin
  S := Trim(ARaw);
  while (System.Length(S) > 0) and (S[System.Length(S)] = '/') do
    SetLength(S, System.Length(S) - 1);
  while (System.Length(S) > 0) and (S[System.Length(S)] = '.') do
    SetLength(S, System.Length(S) - 1);
  S := Trim(S);
  if (System.Length(S) > 4) and (Copy(S, 1, 4) = 'www.') then
    S := Copy(S, 5, System.Length(S) - 4)
  else if (System.Length(S) > 4) and (Copy(LowerCase(S), 1, 4) = 'www.') then
    S := Copy(S, 5, System.Length(S) - 4);
  Result := LowerCase(S);
end;

function FetchDomainsNormalizeAtomic(const AAllowed, AExcluded: TStringArray;
  out ANormAllowed, ANormExcluded: TStringArray): Boolean;
var
  I: Integer;
  N: string;
begin
  ANormAllowed := nil;
  ANormExcluded := nil;
  for I := 0 to High(AAllowed) do
  begin
    if Trim(AAllowed[I]) = '' then
      Continue;
    N := FetchNormalizeDomain(AAllowed[I]);
    if N = '' then
      Exit(False);
    SetLength(ANormAllowed, System.Length(ANormAllowed) + 1);
    ANormAllowed[High(ANormAllowed)] := N;
  end;
  for I := 0 to High(AExcluded) do
  begin
    if Trim(AExcluded[I]) = '' then
      Continue;
    N := FetchNormalizeDomain(AExcluded[I]);
    if N = '' then
      Exit(False);
    SetLength(ANormExcluded, System.Length(ANormExcluded) + 1);
    ANormExcluded[High(ANormExcluded)] := N;
  end;
  Result := True;
end;

function StripBrackets(const S: string): string;
begin
  if (System.Length(S) >= 2) and (S[1] = '[') and
    (S[System.Length(S)] = ']') then
    Result := Copy(S, 2, System.Length(S) - 2)
  else
    Result := S;
end;

function FetchIsExplicitLocalHost(const AHost: string): Boolean;
var
  H, T: string;
  V: Int64;
begin
  H := LowerCase(Trim(AHost));
  while (System.Length(H) > 0) and (H[System.Length(H)] = '.') do
    SetLength(H, System.Length(H) - 1);
  H := StripBrackets(Trim(H));
  { T7：zone 链路本地停放——含 '%' 的主机一律不视为显式本地（fe80::%eth0 类
    永不经此旗放行；对照 DNS 后验同规则）。 }
  if Pos('%', H) > 0 then
    Exit(False);
  if H = 'localhost' then
    Exit(True);
  if Copy(H, 1, 4) = kFetchLoopbackV4Prefix then
  begin
    T := Copy(H, 5, System.Length(H));
    if (T <> '') and TryStrToInt(T, V) then
    begin
      if (V < 0) or (V > 255) then
      begin
        { 127.x 仅首段判定不够时仍走字面量内网门；此处显式主机要求 127/8 前缀即真 }
      end;
      Exit(True);
    end;
    if Pos('.', T) > 0 then
      Exit(True);
    Exit(False);
  end;
  if (H = kFetchLoopbackV6) or (H = kFetchLoopbackV6Mapped) then
    Exit(True);
  Result := False;
end;

function FetchResolvedIsLoopback(const AIP: string): Boolean;
var
  H: string;
begin
  H := LowerCase(Trim(StripBrackets(Trim(AIP))));
  if Copy(H, 1, 4) = kFetchLoopbackV4Prefix then
    Exit(True);
  if (H = kFetchLoopbackV6) or (H = kFetchLoopbackV6Mapped) then
    Exit(True);
  Result := False;
end;

function FetchDnsPostcheckAllows(const AHost: string;
  const AResolvedIPs: array of string; AAllowLocal: Boolean): Boolean;
var
  I: Integer;
  H: string;
begin
  H := Trim(AHost);
  if H = '' then
    Exit(False);
  if NetHostIsLiteralIntranet(H) then
  begin
    if not (AAllowLocal and FetchIsExplicitLocalHost(H)) then
      Exit(False);
    { 字面量显式回环仍须过解析后验：私网 IP 永不经旗放行。 }
  end
  else if System.Length(AResolvedIPs) = 0 then
    Exit(False);
  for I := 0 to High(AResolvedIPs) do
  begin
    if Trim(AResolvedIPs[I]) = '' then
      Exit(False);
    { T7：解析 IP 含 zone 即拒（无条件；zone 永不经 allow_local 放行。
      NetHostIsLiteralIntranet 已覆盖 10/8、172.16/12、192.168/16、0.0.0.0、
      ::、链路本地、组播、保留、CGNAT 全部字面量，无需 tools 侧第二表）。 }
    if Pos('%', Trim(AResolvedIPs[I])) > 0 then
      Exit(False);
    if NetHostIsLiteralIntranet(Trim(AResolvedIPs[I])) then
    begin
      if not AAllowLocal then
        Exit(False);
      if not FetchIsExplicitLocalHost(H) then
        Exit(False);
      if not FetchResolvedIsLoopback(Trim(AResolvedIPs[I])) then
        Exit(False);
    end;
  end;
  Result := True;
end;

function FetchCacheInit(ATTLSec, AMaxEntries: Integer): TFetchCache;
begin
  Result.Entries := nil;
  if ATTLSec <= 0 then
    Result.TTLMs := kFetchCacheTTLMs
  else
    Result.TTLMs := Int64(ATTLSec) * 1000;
  if AMaxEntries <= 0 then
    Result.MaxEntries := kFetchCacheMaxEntries
  else
    Result.MaxEntries := AMaxEntries;
end;

function FetchCacheShouldCache(AWasTruncated, AHasArtifact: Boolean): Boolean;
begin
  Result := (not AWasTruncated) and (not AHasArtifact);
end;

procedure FetchCachePut(var ACache: TFetchCache; const AUrl, ABody: string;
  AWasTruncated, AHasArtifact: Boolean; ANowMs: Int64);
var
  I, Oldest: Integer;
begin
  if Trim(AUrl) = '' then
    Exit;
  if not FetchCacheShouldCache(AWasTruncated, AHasArtifact) then
    Exit;
  for I := 0 to High(ACache.Entries) do
    if ACache.Entries[I].Url = AUrl then
    begin
      ACache.Entries[I].Body := ABody;
      ACache.Entries[I].InsertedMs := ANowMs;
      Exit;
    end;
  if (ACache.MaxEntries > 0) and
    (System.Length(ACache.Entries) >= ACache.MaxEntries) then
  begin
    Oldest := 0;
    for I := 1 to High(ACache.Entries) do
      if ACache.Entries[I].InsertedMs < ACache.Entries[Oldest].InsertedMs then
        Oldest := I;
    ACache.Entries[Oldest].Url := AUrl;
    ACache.Entries[Oldest].Body := ABody;
    ACache.Entries[Oldest].InsertedMs := ANowMs;
    Exit;
  end;
  SetLength(ACache.Entries, System.Length(ACache.Entries) + 1);
  ACache.Entries[High(ACache.Entries)].Url := AUrl;
  ACache.Entries[High(ACache.Entries)].Body := ABody;
  ACache.Entries[High(ACache.Entries)].InsertedMs := ANowMs;
end;

function FetchCacheGet(const ACache: TFetchCache; const AUrl: string;
  ANowMs: Int64; out ABody: string): Boolean;
var
  I: Integer;
begin
  ABody := '';
  if Trim(AUrl) = '' then
    Exit(False);
  for I := 0 to High(ACache.Entries) do
    if ACache.Entries[I].Url = AUrl then
    begin
      if (ANowMs - ACache.Entries[I].InsertedMs < ACache.TTLMs) and
        (ANowMs >= ACache.Entries[I].InsertedMs) then
      begin
        ABody := ACache.Entries[I].Body;
        Exit(True);
      end;
      Exit(False);
    end;
  Result := False;
end;

function FetchOverflowToArtifact(ABodyBytes, AInlineBudget: Integer;
  AWasTruncated: Boolean): Boolean;
begin
  if AWasTruncated then
    Exit(True);
  if AInlineBudget <= 0 then
    AInlineBudget := MAX_TOOL_OUTPUT_BYTES;
  Result := ABodyBytes > AInlineBudget;
end;

end.
