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
  code888.protocol,
  code888.tools.base,
  code888.workspace.permission;

const
  TOOL_FETCHURL = 'FetchUrl';

  kFetchMaxBytesCap = 1048576;    { max_bytes 钳制上限 1 MiB（防内存风暴） }
  { 超时/字节缺省：调用方显式 max_bytes/timeout_ms 优先；缺省由
    ResolveFetchTimeoutMs/ClampFetchBytes 按“显式 > 配置 > 内置缺省”解析，
    配置键见 tools CONTRACT（tools.fetch_timeout_ms/max_bytes）。 }
  kFetchTimeoutDefaultMs = 30000; { 内置缺省 30s }
  kFetchTimeoutMaxMs = 120000;    { 上限 120s（Exec 默认超时同量级） }

type
  { 传输端口（实传=core.http；测试=fake）。Send 语义：GET url 取全文。 }
  IFetchTransport = interface
    ['{F37C2E10-6E88-4A2B-9C31-888F37C20001}']
    function Get(const AUrl: string; ATimeoutMs: Int64;
      out ABody: string; out Err: string): Boolean;
  end;

  TFetchTransportFactory = function: IFetchTransport;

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
    function Get(const AUrl: string; ATimeoutMs: Int64;
      out ABody: string; out Err: string): Boolean;
  end;

var
  GFetchFactory: TFetchTransportFactory = nil;

function DefaultFetchTransport: IFetchTransport;
begin
  Result := TCoreHttpFetchTransport.Create;
end;

procedure SetFetchTransportFactory(AFactory: TFetchTransportFactory);
begin
  GFetchFactory := AFactory;
end;

function ActiveTransport: IFetchTransport;
begin
  if Assigned(GFetchFactory) then
    Result := GFetchFactory()
  else
    Result := DefaultFetchTransport;
end;

function TCoreHttpFetchTransport.Get(const AUrl: string; ATimeoutMs: Int64;
  out ABody: string; out Err: string): Boolean;
var
  Client: IHttpClient;
begin
  ABody := '';
  Err := '';
  try
    Client := NewHttpClient.WithTimeout(ATimeoutMs);
    ABody := HttpGetString(Client, AUrl);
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
    Err := 'url must be a non-empty string';
    Exit(False);
  end;
  Ep := FetchHostFromUrl(AUrl);
  if Ep.Host = '' then
  begin
    Err := 'url host unparseable or scheme must be http/https';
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
      Err := 'endpoint denied by denylist (configure tools.net_denied_domains)';
      Exit(False);
    end;
  if PermCtx.Profile = ppReadOnly then
  begin
    Err := 'fetch refused under read-only profile';
    Exit(False);
  end;
  Err := 'endpoint not allowed (empty allowlist; configure tools.net_allowed_domains)';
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
      'input must be an object');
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
  if not Transport.Get(Url, Timeout, Body, Err) then
  begin
    AResult := MakeErrResultCtx(TOOL_FETCHURL, ACtx.LogicalRoot, AInput,
      'fetch failed: ' + Err);
    Exit(False);
  end;
  { 截断：先裁 max_bytes（防内存风暴），再过 S4 全局帽单源。
    max_bytes 触发的 marker 必须在 TruncateToolResult 之前落定——全局帽
    只在超 51200 时改写，200B 级用例 marker 原样保留（见 K3 门测）。 }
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

end.
