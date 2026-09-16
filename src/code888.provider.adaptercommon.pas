unit code888.provider.adaptercommon;
{**
 * 适配器公共工具（P1 复用度）：openai/anthropic 双适配器共用的消息 → wire 文本映射与
 * 累计结果错误探测。schema 字段名差异留在各适配器内，公共逻辑只此一份。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  nextpas.core.text.builder,
  nextpas.core.text.view,
  nextpas.core.text.conv,
  code888.protocol,
  code888.provider,
  code888.provider.transport;

type
  TStreamDeltaArray = code888.provider.TStreamDeltaArray;

  { SSE 活流 mapper 抽象：三适配器单引擎共用泵契约 }
  TSSEDeltaMapperBase = class
  public
    function Handle(const APayload: string): Boolean; virtual; abstract;
    procedure Finish; virtual; abstract;
    function TakeNext(out Delta: TStreamDelta): Boolean; virtual; abstract;
    procedure SynthError(const ACode, AMsg: string); virtual; abstract;
  end;

  { [DONE] 策略：openai 协议尾=Terminate；anthropic/responses 仅跳过=Skip }
  TSSEDonePolicy = (sseDoneSkip, sseDoneTerminate);

  { SSE 活流泵单源：feeder+reader+mapper 边读边解逐 delta 吐出 }
  TLSSECompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FReader: IReader;
    FFeeder: TSSEFeeder;
    FMapper: TSSEDeltaMapperBase;
    FDonePolicy: TSSEDonePolicy;
    FFinished: Boolean;
    FCancelled: Boolean;
    FCancelEmitted: Boolean;
    FErrorAware: ISSEErrorAware;
    procedure FeedEvents(const Evs: TSSEventArray);
  public
    constructor Create(const AReader: IReader;
      const AMapper: TSSEDeltaMapperBase; ADonePolicy: TSSEDonePolicy);
    destructor Destroy; override;
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

{ TStringView → string（core.text.view 便利别名） }
function ViewToStr(const V: TStringView): string;
{ 消息全部文本 part 合并（多段用换行连接；safety-only，不参与 JSON 结构） }
function MessageTextContent(const M: TMessage): string;
{ 工具结果 → 字符串（失败→Error；文本→Text；JSON→Output。适配器 wire content 共用） }
function ToolResultText(const R: TToolResult): string;
{ 累计结果中是否含 sdkError；有则回传 code/message（截断 ErrorMessage 为空时回 Code） }
function AccHasSdkError(const Acc: TStreamDeltaArray; out Code, Msg: string): Boolean;

{ K63/K64 双适配器活流共用：读尽 IReader 为文本（非 200 错误详情排空用） }
function DrainReaderText(const R: IReader): string;

{ 刀 56：data URI → mime + base64 载荷（双适配器出站图像块共用）。
  要求 `data:image/<sub>;base64,<payload>` 且 mime ∈ (png,jpeg,gif,webp)
  （anthropic/openai 官方支持面）；其余（svg 等 / 非 base64 / 非 image）
  fail-closed False，调用方跳过该 part。AMime 规范小写。 }
function SplitImageDataUri(const ARef: string; out AMime, AB64: string): Boolean;

{ 消息中存在至少一个可出站编码的图片 part（SplitImageDataUri 成功） }
function MessageHasEncodableImage(const M: TMessage): Boolean;

{ K70/B8 三家共享：401 单次刷新守卫（不占 K70 预算）。
  ARefreshed 为本调用已刷新旗标（调用方局部，初值 False）；
  成功轮换出新 key 时更新 AAPIKey 并置旗返 True，
  否则（无名/同值/空值/已刷）返 False。单源 TryRefreshAPIKey。 }
function AuthRefreshOnce(var ARefreshed: Boolean; const AKeyEnvName: string;
  var AAPIKey: string): Boolean;

{ K70 三家共享重试泵：OpenSSE 头前有界重试（零字节交付安全域）。
  发起失败与 429/5xx 丢弃错误 reader 重开全新管道（指数退避 + Retry-After
  提示同帽）；401 经 AuthRefreshOnce 重建（就地补 auth 头复用 body，
  零拷贝，不占预算）；进入泵后的头后中断由调用方泵经 K69 呈现，绝不重试。
  成功时 AStatus=200 且 AReader 为活体；终态直接 raise（含 401 点名 env）。
  ABearerAuth=True 用 Authorization Bearer（openai/responses），
  False 用 x-api-key（anthropic）——线协议头形差异保留。 }
procedure OpenStreamWithRetry(const ATransport: ILLMStreamTransport;
  var Req: TLLMHttpRequest; var AAPIKey: string; const AKeyEnvName: string;
  AMaxRetries: Integer; ABaseMs: Int64; ABearerAuth: Boolean;
  out AStatus: Integer; out AReader: IReader);

implementation

uses
  code888.provider.sse,
  nextpas.core.platform.thread;

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function DrainReaderText(const R: IReader): string;
var
  Buf: array[0..4095] of Byte;
  N: SizeInt;
  B: IStringBuilder;
begin
  Result := '';
  if R = nil then
    Exit;
  B := MakeStringBuilder(8192);
  repeat
    N := SizeInt(R.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
      Break;
    B.AppendView(TStringView.Create(@Buf[0], N));
  until False;
  Result := B.ToString;
end;

function MessageTextContent(const M: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkText then
    begin
      if Result <> '' then
        Result := Result + #10;
      Result := Result + M.Parts[I].Text;
    end;
end;

function ToolResultText(const R: TToolResult): string;
begin
  if not R.Ok then
    Result := R.Error
  else if R.BodyKind = trbText then
    Result := R.Text
  else if R.BodyKind = trbJson then
  begin
    Result := string(R.Output);
    if Result = '' then
      Result := '{}';
  end
  else
    Result := R.Text;
end;

function AccHasSdkError(const Acc: TStreamDeltaArray; out Code, Msg: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  Code := '';
  Msg := '';
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkError then
    begin
      Code := Acc[I].ErrorCode;
      Msg := Acc[I].ErrorMessage;
      if Msg = '' then
        Msg := Code;
      Exit(True);
    end;
end;

function SplitImageDataUri(const ARef: string; out AMime, AB64: string): Boolean;
const
  kPrefix = 'data:image/';
var
  LSemi, LComma: Integer;
  LSub, LEnc: string;
begin
  AMime := '';
  AB64 := '';
  Result := False;
  if System.Copy(ARef, 1, System.Length(kPrefix)) <> kPrefix then
    Exit;
  LSemi := System.Pos(';', ARef);
  LComma := System.Pos(',', ARef);
  if (LSemi < 1) or (LComma <= LSemi) then
    Exit;
  LSub := LowerCase(System.Copy(ARef, System.Length(kPrefix) + 1,
    LSemi - System.Length(kPrefix) - 1));
  LEnc := System.Copy(ARef, LSemi + 1, LComma - LSemi - 1);
  if LEnc <> 'base64' then
    Exit;
  { anthropic/openai 官方支持面；svg 等矢量格式不入站 }
  if not ((LSub = 'png') or (LSub = 'jpeg') or (LSub = 'gif') or
     (LSub = 'webp')) then
    Exit;
  AMime := 'image/' + LSub;
  AB64 := System.Copy(ARef, LComma + 1, System.Length(ARef) - LComma);
  Result := AB64 <> '';
end;

function MessageHasEncodableImage(const M: TMessage): Boolean;
var
  I: Integer;
  LMime, LB64: string;
begin
  Result := False;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkImage then
      if SplitImageDataUri(M.Parts[I].ImageRef, LMime, LB64) then
        Exit(True);
end;

function AuthRefreshOnce(var ARefreshed: Boolean; const AKeyEnvName: string;
  var AAPIKey: string): Boolean;
var
  LNew: string;
begin
  Result := False;
  if ARefreshed then
    Exit;
  if TryRefreshAPIKey(AKeyEnvName, AAPIKey, LNew) then
  begin
    AAPIKey := LNew;
    ARefreshed := True;
    Result := True;
  end;
end;

{ 就地补 auth 头复用 body（与各家 BuildOutbound 等价：body 不含 key，
  仅头差；避免重建分配，零拷贝复用）。 }
procedure PatchAuthHeader(var Req: TLLMHttpRequest; const AKey: string;
  ABearerAuth: Boolean);
var
  I: Integer;
begin
  if ABearerAuth then
  begin
    for I := 0 to High(Req.Headers) do
      if LowerCase(Req.Headers[I].Name) = 'authorization' then
      begin
        Req.Headers[I].Value := 'Bearer ' + AKey;
        Exit;
      end;
    if AKey <> '' then
      AppendLLMHeader(Req.Headers, 'Authorization', 'Bearer ' + AKey);
  end
  else
  begin
    for I := 0 to High(Req.Headers) do
      if LowerCase(Req.Headers[I].Name) = 'x-api-key' then
      begin
        Req.Headers[I].Value := AKey;
        Exit;
      end;
    if AKey <> '' then
      AppendLLMHeader(Req.Headers, 'x-api-key', AKey);
  end;
end;

procedure OpenStreamWithRetry(const ATransport: ILLMStreamTransport;
  var Req: TLLMHttpRequest; var AAPIKey: string; const AKeyEnvName: string;
  AMaxRetries: Integer; ABaseMs: Int64; ABearerAuth: Boolean;
  out AStatus: Integer; out AReader: IReader);
var
  LAttempt: Integer;
  LAuthRefreshed: Boolean;
  LBody: string;
  LHintMs: Int64;
  LHint: ISSERetryHint;
  StStatusLocal: Integer;
  StReaderLocal: IReader;
  StErr: string;
  LE: ELLMError;
begin
  LAttempt := 0;
  LAuthRefreshed := False;
  while True do
  begin
    if not ATransport.OpenSSE(Req, StStatusLocal, StReaderLocal, StErr) then
    begin
      if LAttempt < AMaxRetries then
      begin
        Inc(LAttempt);
        StReaderLocal := nil;
        platform_thread_sleep_ns(UInt64(
          LLMRetryBackoffMs(LAttempt, ABaseMs)) * 1000000);
        Continue;
      end;
      raise ELLMError.CreateEx(lecTransport, StErr);
    end;
    if StStatusLocal <> 200 then
    begin
      LBody := DrainReaderText(StReaderLocal);
      if (StStatusLocal = 401) and
        AuthRefreshOnce(LAuthRefreshed, AKeyEnvName, AAPIKey) then
      begin
        StReaderLocal := nil;
        LHint := nil;
        PatchAuthHeader(Req, AAPIKey, ABearerAuth);
        Continue;
      end;
      LHintMs := -1;
      LHint := nil;
      if (StReaderLocal <> nil) and
        (StReaderLocal.QueryInterface(ISSERetryHint, LHint) = 0) then
        LHintMs := LHint.LastRetryAfterMs;
      LHint := nil;
      if (LAttempt < AMaxRetries) and LLMStatusIsRetryable(StStatusLocal) then
      begin
        Inc(LAttempt);
        StReaderLocal := nil;
        platform_thread_sleep_ns(UInt64(
          LLMStreamRetryDelayMs(LAttempt, ABaseMs, LHintMs)) * 1000000);
        Continue;
      end;
      LE := MapHttpStatusToLLMError(StStatusLocal, LBody, LHintMs);
      if (StStatusLocal = 401) and (AKeyEnvName <> '') then
        LE.Message := LE.Message + ' (check ' + AKeyEnvName + ')';
      raise LE;
    end;
    AStatus := StStatusLocal;
    AReader := StReaderLocal;
    Exit;
  end;
end;

constructor TLSSECompletion.Create(const AReader: IReader;
  const AMapper: TSSEDeltaMapperBase; ADonePolicy: TSSEDonePolicy);
begin
  inherited Create;
  FMapper := AMapper;
  FDonePolicy := ADonePolicy;
  FFinished := False;
  FCancelled := False;
  FCancelEmitted := False;
  try
    FFeeder := TSSEFeeder.Create;
  except
    FMapper.Free;
    FMapper := nil;
    raise;
  end;
  FReader := AReader;
  if (AReader <> nil) and
    (AReader.QueryInterface(ISSEErrorAware, FErrorAware) <> 0) then
    FErrorAware := nil;
end;

destructor TLSSECompletion.Destroy;
begin
  FReader := nil;
  FErrorAware := nil;
  FMapper.Free;
  FFeeder.Free;
  inherited;
end;

procedure TLSSECompletion.FeedEvents(const Evs: TSSEventArray);
var
  I: Integer;
begin
  for I := 0 to High(Evs) do
  begin
    if IsSSEDonePayload(Evs[I].Data) then
    begin
      if FDonePolicy = sseDoneTerminate then
      begin
        FMapper.Finish;
        FFinished := True;
        Break;
      end;
      Continue;
    end;
    if not FMapper.Handle(Evs[I].Data) then
    begin
      FFinished := True;
      Break;
    end;
  end;
end;

function TLSSECompletion.NextDelta(out Delta: TStreamDelta): Boolean;
var
  Evs: TSSEventArray;
  Buf: array[0..4095] of Byte;
  S: string;
  N: SizeInt;
  LErr: string;
begin
  if FCancelled then
  begin
    if FCancelEmitted then
    begin
      Delta := EmptyStreamDelta;
      Exit(False);
    end;
    FCancelEmitted := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frCancelled;
    Delta.Done := True;
    Exit(True);
  end;

  repeat
    if FMapper.TakeNext(Delta) then
      Exit(True);
    if FFinished or (FReader = nil) then
      Break;
    N := SizeInt(FReader.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
    begin
      FReader := nil;
      FFeeder.Finish(Evs);
      FeedEvents(Evs);
      if (FErrorAware <> nil) and FErrorAware.TerminalError(LErr) then
      begin
        FMapper.SynthError('transport_error', LErr);
        FFinished := True;
      end
      else
      begin
        FMapper.Finish;
        FFinished := True;
      end;
    end
    else
    begin
      SetLength(S, N);
      Move(Buf[0], S[1], N);
      FFeeder.Feed(S, Evs);
      FeedEvents(Evs);
    end;
  until False;
  Delta := EmptyStreamDelta;
  Result := False;
end;

procedure TLSSECompletion.Cancel;
begin
  FCancelled := True;
  FFinished := True;
  FReader := nil;
end;

end.