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
  THttpLLMTransport = class(TInterfacedObject, ILLMTransport)
  private
    FCore: IHttpTransport;
    FLastCoreUrl: string;
    FLastMethod: string;
  public
    constructor Create(const ACore: IHttpTransport);
    function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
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
  B: THttpRequestBuilder;
  HttpReq: IHttpRequest;
  HttpResp: IHttpResponse;
  I: Integer;
  Method: THttpMethod;
  CT: string;
begin
  Result := EmptyLLMResponse;
  if FCore = nil then
  begin
    Result.Status := 500;
    Result.Body := 'http transport: no IHttpTransport';
    Result.ContentType := 'text/plain';
    Exit;
  end;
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
  HttpReq := B.Build;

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
