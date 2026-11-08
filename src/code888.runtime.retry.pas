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
  nextpas.core.async.cancellation,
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
    { 主子共用执行器门控/等待/事件（request 与 subagent 同源；D） }
    function ShouldRetry(const E: ELLMError; AAttempt: Integer): Boolean;
    function ShouldRetryFold(ABroken: Boolean; AAttempt: Integer): Boolean;
    function WaitForRetry(const ACancel: IAsyncCancellationToken;
      ADelayMs: Int64): Boolean;
    { 事件 + 延迟同源（返回本次延迟供取消感知等待复用；决定性退避无随机） }
    function EmitRetry(const E: ELLMError; AAttempt1Based: Integer): Int64;
    function EmitStreamRetry(const AReason: string;
      AAttempt1Based: Integer): Int64;
    procedure AppendRetryEvent(const E: ELLMError; AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure AppendRetryEventDetail(const E: ELLMError; AAttempt, AMax: Integer;
      ADelayMs: Int64; const ARate: array of string);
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
{ 主子门控纯函数单源（request 方法与 subagent 经此收敛；零堆分配） }
function RetryShouldRetry(ARetryable: Boolean; AAttempt,
  AMaxRetries: Integer): Boolean;
function RetryShouldRetryFold(ABroken: Boolean; AAttempt,
  AMaxRetries: Integer): Boolean;
{ 取消感知等待单源（nil 令牌/非正延迟吸收，零拷贝接口引用） }
function RetryWait(const ACancel: IAsyncCancellationToken;
  ADelayMs: Int64): Boolean;

implementation

uses
  nextpas.core.agent.resilience,
  nextpas.core.json,
  nextpas.core.json.builder,
  code888.shared.tokens;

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

function RetryShouldRetry(ARetryable: Boolean; AAttempt,
  AMaxRetries: Integer): Boolean;
begin
  if AMaxRetries < 0 then
    AMaxRetries := 0;
  if AAttempt < 0 then
    AAttempt := 0;
  Result := ARetryable and (AAttempt < AMaxRetries);
end;

function RetryShouldRetryFold(ABroken: Boolean; AAttempt,
  AMaxRetries: Integer): Boolean;
begin
  if AMaxRetries < 0 then
    AMaxRetries := 0;
  if AAttempt < 0 then
    AAttempt := 0;
  Result := ABroken and (AAttempt < AMaxRetries);
end;

{ 单源落 shared.tokens，直调 core 禁止 }
function RetryWait(const ACancel: IAsyncCancellationToken;
  ADelayMs: Int64): Boolean;
begin
  Result := code888.shared.tokens.RetryWait(ACancel, ADelayMs);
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
  if E = nil then
    Exit(False);
  { R918：单一纯类型谓词，与 BuildPolicy.RetryOn / LLMStatusIsRetryable /
    core.agent.errors.IsRetryable 同口径（三仓对照 §3.36：codex 枚举+status
    白名单、opencode `_tag` switch + `Timeout→false`、grok `match self` +
    `should_retry(u16)`，三家都不看 message 文本、不把 Retry-After 当资格）。
    旧实现「类型 OR RetryAfterMs>=0 OR message 含 timeout/timed out」是
    fail-open：401 body 写 'upstream timed out' 会被静默重试 2 次，烧预算
    并掩盖认证失败；且与 docs/runtime/CONTRACT.md S14「只重试瞬态
    lecRateLimited/lecTransport、认证/协议坏帧/取消一律不重试」直接冲突。
    RetryAfterMs 仍在 RetryDelayMs 里只决定等多久（docs/remediation.md:189 的「Retry-After 优先」= 等待时长优先，非可重试判据）。 }
  Result := (E.Code = lecRateLimited) or (E.Code = lecTransport);
end;

function TRuntimeRetry.RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
begin
  if E = nil then
    Exit(BackoffMs(AAttempt));
  if E.RetryAfterMs >= 0 then
    Exit(LLMClampRetryHintMs(E.RetryAfterMs));
  Result := BackoffMs(AAttempt);
end;

function TRuntimeRetry.BackoffMs(AAttempt: Integer): Int64;
begin
  { R-series T-PR1 薄转发：退避数学单源 LLMBackoffCoreMs（provider 侧）；
    外帽层唯一入口（FMaxDelayMs 缺省 30000 不动）。 }
  Result := LLMBackoffCoreMs(AAttempt, FInitialDelayMs, FMaxDelayMs);
end;

function TRuntimeRetry.ShouldRetry(const E: ELLMError;
  AAttempt: Integer): Boolean;
begin
  if E = nil then
    Exit(False);
  Result := RetryShouldRetry(ErrorRetryable(E), AAttempt,
    FProviderMaxRetries);
end;

function TRuntimeRetry.ShouldRetryFold(ABroken: Boolean;
  AAttempt: Integer): Boolean;
begin
  Result := RetryShouldRetryFold(ABroken, AAttempt, FProviderMaxRetries);
end;

function TRuntimeRetry.WaitForRetry(const ACancel: IAsyncCancellationToken;
  ADelayMs: Int64): Boolean;
begin
  Result := RetryWait(ACancel, ADelayMs);
end;

function TRuntimeRetry.EmitRetry(const E: ELLMError;
  AAttempt1Based: Integer): Int64;
begin
  if E = nil then
    Exit(0);
  if AAttempt1Based < 1 then
    AAttempt1Based := 1;
  Result := RetryDelayMs(E, AAttempt1Based);
  AppendRetryEvent(E, AAttempt1Based, FProviderMaxRetries, Result);
end;

function TRuntimeRetry.EmitStreamRetry(const AReason: string;
  AAttempt1Based: Integer): Int64;
begin
  if AAttempt1Based < 1 then
    AAttempt1Based := 1;
  Result := BackoffMs(AAttempt1Based);
  AppendStreamRetryEvent(AReason, AAttempt1Based, FProviderMaxRetries,
    Result);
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
  AppendRetryEventDetail(E, AAttempt, AMax, ADelayMs, []);
end;

{ R-series T-PR7：RateLimit 明细进事件载荷（有则填，无则缺席不臆造——沿用量
  breakdown 纪律；ARate headers 形 `name=value` 数组，由 request 机拼事件时摘取
  TLLMHttpResponse.Headers 透传；`[]` = 无明细旧形）。 }
procedure TRuntimeRetry.AppendRetryEventDetail(const E: ELLMError; AAttempt,
  AMax: Integer; ADelayMs: Int64; const ARate: array of string);
var
  B: IJsonBuilder;
  Ev: TEvent;
  I, P: Integer;
begin
  if (FSession = nil) or (E = nil) then
    Exit;
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('state'); B.Str('Inferring');
  B.Key('retry_attempt'); B.Int(AAttempt);
  B.Key('retry_max'); B.Int(AMax);
  B.Key('error_code'); B.Str(LLMErrorCodeToStr(E.Code));
  B.Key('delay_ms'); B.Int(ADelayMs);
  B.Key('reason'); B.Str(E.Message);
  for I := 0 to High(ARate) do
  begin
    P := Pos('=', ARate[I]);
    if P > 1 then
    begin
      B.Key('rl_' + Copy(ARate[I], 1, P - 1));
      B.Str(Copy(ARate[I], P + 1, High(Integer)));
    end;
  end;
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
