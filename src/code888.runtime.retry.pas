unit code888.runtime.retry;
{**
 * runtime retry 簇（God-object 拆分第五片）。
 * 策略 / 退避 / 重试事件 / RetryNote 状态机单源，零拷贝延迟计算。
 * 对照 codex responses_retry + opencode session/retry 三家择优。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.thread.intf,
  nextpas.core.agent.base.types,
  nextpas.core.agent.retry,
  code888.protocol,
  code888.session,
  code888.provider;

type
  TRetryNoteCb = procedure(const ANote: string);

  TRuntimeRetry = class
  private
    FSession: TSession;
    FProviderMaxRetries: Integer;
    FInitialDelayMs: Int64;
    FMaxDelayMs: Int64;
    FRetryNote: string;
    FRetryRemainMs0: Int64;
    FRetrySetTick: UInt64;
    FRetryNoteCb: TRetryNoteCb;
    function NowTs: string;
  public
    constructor Create;
    procedure BindSession(ASession: TSession);
    procedure SetPolicy(AMaxRetries: Integer; AInitialDelayMs, AMaxDelayMs: Int64);
    function BuildPolicy: TRetryPolicy;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    procedure AppendRetryEvent(const E: ELLMError; AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure AppendStreamRetryEvent(const AReason: string; AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure SetNote(const ANote: string; ARemainMs: Int64);
    procedure ClearNote;
    procedure SetCallback(ACb: TRetryNoteCb);
    property MaxRetries: Integer read FProviderMaxRetries;
    property InitialDelayMs: Int64 read FInitialDelayMs;
    property MaxDelayMs: Int64 read FMaxDelayMs;
    property Note: string read FRetryNote;
    property RemainMs0: Int64 read FRetryRemainMs0;
    property SetTick: UInt64 read FRetrySetTick;
  end;

function RetryNoteText(AAttempt, AMax: Integer; const AErrorCode: string): string;
function RetryRemainNow(ARemainMs0: Int64; ASetTick, ANowTick: UInt64): Int64;

implementation

uses
  nextpas.core.json,
  nextpas.core.json.builder;

function RetryNoteText(AAttempt, AMax: Integer; const AErrorCode: string): string;
begin
  Result := '重试 ' + IntToStr(AAttempt) + '/' + IntToStr(AMax) + ' · ' + AErrorCode;
end;

function RetryRemainNow(ARemainMs0: Int64; ASetTick, ANowTick: UInt64): Int64;
var
  Elapsed: UInt64;
begin
  if (ARemainMs0 <= 0) or (ANowTick <= ASetTick) then
    Exit(ARemainMs0);
  Elapsed := ANowTick - ASetTick;
  if Int64(Elapsed) >= ARemainMs0 then
    Exit(0);
  Result := ARemainMs0 - Int64(Elapsed);
end;

constructor TRuntimeRetry.Create;
begin
  inherited Create;
  FProviderMaxRetries := 2;
  FInitialDelayMs := 2000;
  FMaxDelayMs := 30000;
  FRetryNote := '';
  FRetryRemainMs0 := 0;
  FRetrySetTick := 0;
end;

procedure TRuntimeRetry.BindSession(ASession: TSession);
begin
  FSession := ASession;
end;

function TRuntimeRetry.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntimeRetry.SetPolicy(AMaxRetries: Integer; AInitialDelayMs, AMaxDelayMs: Int64);
begin
  if AMaxRetries < 0 then AMaxRetries := 0;
  if AInitialDelayMs < 0 then AInitialDelayMs := 0;
  if AMaxDelayMs < 0 then AMaxDelayMs := 0;
  if AMaxDelayMs < AInitialDelayMs then
    AMaxDelayMs := AInitialDelayMs;
  FProviderMaxRetries := AMaxRetries;
  FInitialDelayMs := AInitialDelayMs;
  FMaxDelayMs := AMaxDelayMs;
end;

function TRuntimeRetry.BuildPolicy: TRetryPolicy;
begin
  Result := TRetryPolicy.Default;
  Result.MaxAttempts := FProviderMaxRetries + 1;
  if Result.MaxAttempts < 1 then
    Result.MaxAttempts := 1;
  Result.InitialDelayMs := FInitialDelayMs;
  Result.MaxDelayMs := FMaxDelayMs;
  Result.Jitter := 0.1;
  Result.MaxTotalRetryMs := 120000;
  Result.RespectRetryAfter := True;
  Result.RetryOn := [aecRateLimited, aecTransport, aecTimeout, aecServer];
end;

function TRuntimeRetry.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := (E.Code = lecRateLimited) or (E.Code = lecTransport) or (E.RetryAfterMs >= 0);
  if not Result then
    Result := (Pos('timeout', LowerCase(E.Message)) > 0) or (Pos('timed out', LowerCase(E.Message)) > 0);
end;

function TRuntimeRetry.RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
begin
  if E.RetryAfterMs >= 0 then
    Exit(LLMClampRetryHintMs(E.RetryAfterMs));
  Result := BackoffMs(AAttempt);
end;

function TRuntimeRetry.BackoffMs(AAttempt: Integer): Int64;
var
  Delay: Int64;
  I: Integer;
  LJit, LFrac: Double;
  U: UInt64;
const
  CTWO_POW_64: Double = 18446744073709551616.0;
begin
  Delay := FInitialDelayMs;
  for I := 1 to AAttempt - 1 do
  begin
    if Delay > High(Int64) div 2 then
    begin
      Delay := FMaxDelayMs;
      Break;
    end;
    if Delay > FMaxDelayMs div 2 then
    begin
      Delay := FMaxDelayMs;
      Break;
    end;
    Delay := Delay * 2;
    if Delay > FMaxDelayMs then
      Delay := FMaxDelayMs;
  end;
  if Delay <= 0 then
    Exit(Delay);
  LJit := 0.1;
  U := QWord(AAttempt) * 2654435761 xor QWord(Delay) * QWord(6364136223846793005);
  LFrac := (1.0 - LJit) + (2.0 * LJit) * (U / CTWO_POW_64);
  Result := Round(Delay * LFrac);
  if Result < 0 then Result := 0;
  if Result > FMaxDelayMs then Result := FMaxDelayMs;
end;

procedure TRuntimeRetry.SetNote(const ANote: string; ARemainMs: Int64);
begin
  FRetryNote := ANote;
  if ARemainMs < 0 then
    ARemainMs := 0;
  FRetryRemainMs0 := ARemainMs;
  FRetrySetTick := GetTickCount64;
  if FRetryNoteCb <> nil then
    FRetryNoteCb(ANote);
end;

procedure TRuntimeRetry.ClearNote;
begin
  if FRetryNote <> '' then
    SetNote('', 0);
end;

procedure TRuntimeRetry.SetCallback(ACb: TRetryNoteCb);
begin
  FRetryNoteCb := ACb;
end;

procedure TRuntimeRetry.AppendRetryEvent(const E: ELLMError; AAttempt, AMax: Integer; ADelayMs: Int64);
var
  B: IJsonBuilder;
  Ev: TEvent;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('state'); B.Str('Inferring');
  B.Key('retry_attempt'); B.Int(AAttempt);
  B.Key('retry_max'); B.Int(AMax);
  B.Key('error_code'); B.Str(LLMErrorCodeToStr(E.Code));
  B.Key('delay_ms'); B.Int(ADelayMs);
  B.Key('reason'); B.Str(E.Message);
  B.EndObject;
  Ev := MakeSessionStateEvent(FSession.NextId('ev'), NowTs, 'runtime', B.ToString);
  FSession.AppendEvent(Ev);
  SetNote(RetryNoteText(AAttempt, AMax, LLMErrorCodeToStr(E.Code)), ADelayMs);
end;

procedure TRuntimeRetry.AppendStreamRetryEvent(const AReason: string; AAttempt, AMax: Integer; ADelayMs: Int64);
var
  B: IJsonBuilder;
  Ev: TEvent;
begin
  if FSession = nil then
    Exit;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('state'); B.Str('Inferring');
  B.Key('retry_attempt'); B.Int(AAttempt);
  B.Key('retry_max'); B.Int(AMax);
  B.Key('error_code'); B.Str('transport');
  B.Key('delay_ms'); B.Int(ADelayMs);
  B.Key('reason'); B.Str(AReason);
  B.EndObject;
  Ev := MakeSessionStateEvent(FSession.NextId('ev'), NowTs, 'runtime', B.ToString);
  FSession.AppendEvent(Ev);
  SetNote(RetryNoteText(AAttempt, AMax, 'transport'), ADelayMs);
end;

end.
