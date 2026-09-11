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

implementation

uses
  code888.provider.sse;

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