unit code888.runtime.outcome;
{**
 * runtime.outcome — F03 回合结果代数（纯函数，无 IO/时钟/状态）。
 * 五态 + Failed（诚实失败）：Completed/Retry/RecoverFull/Compacted/
 * OutputLimit/Failed；输入是显式布尔事实，转移只做优先级裁决。
 * 重试分类：rate-limit/provider-internal/transport/truncated；退避仍由
 * runtime.retry 的现有有界 jitter 执行（本单元不改退避）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.provider,
  code888.protocol.types;

type
  TTurnOutcome = (
    toCompleted,
    toRetry,
    toRecoverFull,
    toCompacted,
    toOutputLimit,
    toFailed
  );

  TRetryClass = (
    rcNone,
    rcRateLimit,
    rcProviderInternal,
    rcTransport,
    rcTruncated
  );

  { 显式输入：调用方按真实事件置位；未置位即 false。 }
  TTurnOutcomeInputs = record
    Completed: Boolean;
    RetryExhausted: Boolean;
    FullRebuild: Boolean;
    OverflowCompacted: Boolean;
    OutputLimit: Boolean;
    Cancelled: Boolean;
    HookStop: Boolean;
    MaxSteps: Boolean;
    Failed: Boolean;
  end;

function DefaultTurnOutcomeInputs: TTurnOutcomeInputs;
function TurnOutcomeOf(const AIn: TTurnOutcomeInputs): TTurnOutcome;
function TurnOutcomeToStr(AOutcome: TTurnOutcome): string;
{ 终态是否可重试（Retry 仅表示上一轮失败且预算未尽/已耗尽；调用方用
  RetryClass 决定是否再试）。 }
function TurnOutcomeIsFailure(AOutcome: TTurnOutcome): Boolean;

function RetryClassOfCode(ACode: TLLMErrorCode): TRetryClass;
function RetryClassOfError(const E: ELLMError): TRetryClass;
function RetryClassOfFinishReason(AReason: TFinishReason): TRetryClass;
function RetryClassToStr(AClass: TRetryClass): string;
{ 仅 rate-limit/transport/truncated 默认可重试；provider-internal 由上层
  策略决定（5xx 可重试、协议畸形不可），本函数给保守默认。 }
function RetryClassTransient(AClass: TRetryClass): Boolean;

implementation

function DefaultTurnOutcomeInputs: TTurnOutcomeInputs;
begin
  Result := Default(TTurnOutcomeInputs);
end;

function TurnOutcomeOf(const AIn: TTurnOutcomeInputs): TTurnOutcome;
begin
  { 输出上限是硬边界，先于一切；压缩/重建是已发生的恢复事实。 }
  if AIn.OutputLimit then
    Exit(toOutputLimit);
  if AIn.OverflowCompacted then
    Exit(toCompacted);
  if AIn.FullRebuild then
    Exit(toRecoverFull);
  if AIn.RetryExhausted then
    Exit(toRetry);
  if AIn.Cancelled or AIn.HookStop or AIn.MaxSteps or AIn.Failed then
    Exit(toFailed);
  if AIn.Completed then
    Exit(toCompleted);
  { 空输入 = 没有可宣告的完成事实；诚实失败，不冒充 Completed。 }
  Result := toFailed;
end;

function TurnOutcomeToStr(AOutcome: TTurnOutcome): string;
begin
  case AOutcome of
    toCompleted: Result := 'completed';
    toRetry: Result := 'retry';
    toRecoverFull: Result := 'recover_full';
    toCompacted: Result := 'compacted';
    toOutputLimit: Result := 'output_limit';
    toFailed: Result := 'failed';
  end;
end;

function TurnOutcomeIsFailure(AOutcome: TTurnOutcome): Boolean;
begin
  Result := AOutcome in [toRetry, toFailed];
end;

function RetryClassOfCode(ACode: TLLMErrorCode): TRetryClass;
begin
  case ACode of
    lecRateLimited: Result := rcRateLimit;
    lecTransport: Result := rcTransport;
    lecProtocolMalformed, lecOther: Result := rcProviderInternal;
    lecContextOverflow: Result := rcProviderInternal;
    lecUnauthorized, lecCancelled: Result := rcNone;
    else Result := rcNone;
  end;
end;

function RetryClassOfError(const E: ELLMError): TRetryClass;
begin
  if E = nil then
    Exit(rcNone);
  Result := RetryClassOfCode(E.Code);
end;

function RetryClassOfFinishReason(AReason: TFinishReason): TRetryClass;
begin
  case AReason of
    frLength: Result := rcTruncated;
    frContentFilter, frError: Result := rcProviderInternal;
    frCancelled: Result := rcNone;
    else Result := rcNone;
  end;
end;

function RetryClassToStr(AClass: TRetryClass): string;
begin
  case AClass of
    rcRateLimit: Result := 'rate-limit';
    rcProviderInternal: Result := 'provider-internal';
    rcTransport: Result := 'transport';
    rcTruncated: Result := 'truncated';
    else Result := 'none';
  end;
end;

function RetryClassTransient(AClass: TRetryClass): Boolean;
begin
  Result := AClass in [rcRateLimit, rcTransport, rcTruncated];
end;

end.
