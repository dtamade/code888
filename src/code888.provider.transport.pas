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
  nextpas.core.text.conv;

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
  end;

  TLLMHttpResponse = record
    Status: Integer;
    Body: string;
    ContentType: string;
  end;

  ILLMTransport = interface
    ['{A7C88802-0D01-4F18-9B01-C0DE888F0101}']
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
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

  { 对标 codex stream_idle_timeout：在 RoundTrip 外包一层；
    ForceIdleFail 供门测立刻失败（不挂死 harness） }
  TIdleGuardLLMTransport = class(TInterfacedObject, ILLMTransport)
  private
    FInner: ILLMTransport;
    FIdleTimeoutMs: Int64;
    FForceIdleFail: Boolean;
  public
    constructor Create(const AInner: ILLMTransport; AIdleTimeoutMs: Int64 = 30000);
    procedure SetForceIdleFail(AValue: Boolean);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
    property IdleTimeoutMs: Int64 read FIdleTimeoutMs write FIdleTimeoutMs;
    property Inner: ILLMTransport read FInner;
  end;

function MakeLLMHeader(const AName, AValue: string): TLLMHttpHeader;
procedure AppendLLMHeader(var Arr: TLLMHttpHeaderArray; const AName, AValue: string);
function FindLLMHeader(const Arr: TLLMHttpHeaderArray; const AName: string): string;
function EmptyLLMRequest: TLLMHttpRequest;
function EmptyLLMResponse: TLLMHttpResponse;

implementation

function MakeLLMHeader(const AName, AValue: string): TLLMHttpHeader;
begin
  Result.Name := AName;
  Result.Value := AValue;
end;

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
end;

function EmptyLLMResponse: TLLMHttpResponse;
begin
  Result.Status := 0;
  Result.Body := '';
  Result.ContentType := '';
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
var
  N: Integer;
  R: TLLMHttpResponse;
begin
  R.Status := AStatus;
  R.Body := ABody;
  R.ContentType := AContentType;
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
  Result.Status := FStatus;
  Result.Body := FBody;
  Result.ContentType := FContentType;
end;

constructor TIdleGuardLLMTransport.Create(const AInner: ILLMTransport;
  AIdleTimeoutMs: Int64);
begin
  inherited Create;
  FInner := AInner;
  FIdleTimeoutMs := AIdleTimeoutMs;
  FForceIdleFail := False;
end;

procedure TIdleGuardLLMTransport.SetForceIdleFail(AValue: Boolean);
begin
  FForceIdleFail := AValue;
end;

function TIdleGuardLLMTransport.RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
begin
  if FInner = nil then
  begin
    Result.Status := 500;
    Result.Body := 'idle guard: no inner transport';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  { 旗舰：stall 不挂死测试 — ForceIdle 立刻以 transport 错返回 }
  if FForceIdleFail then
  begin
    Result.Status := 408; { Request Timeout 语义贴近 idle }
    Result.Body := 'stream_idle_timeout after ' + IntToStr(FIdleTimeoutMs) + 'ms';
    Result.ContentType := 'text/plain';
    Exit;
  end;
  Result := FInner.RoundTrip(Req);
  { 整包路径：空 body 且期望 SSE 时可视为 idle（可选） }
  if (FIdleTimeoutMs > 0) and (Result.Status = 200) and (Result.Body = '') and
    (Pos('event-stream', LowerCase(Result.ContentType)) > 0) then
  begin
    Result.Status := 408;
    Result.Body := 'stream_idle_timeout: empty SSE body';
    Result.ContentType := 'text/plain';
  end;
end;

end.
