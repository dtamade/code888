program test_retry;

{**
 * runtime retry 执行器与宿主收敛门测（D）。
 * 主子共用执行器（门控/退避/事件/取消同源 retry 单源）+ 宿主五函数经
 * 基类组合（TRetryHostBase）+ test-runtime 接线。
 * 对照 codex responses_retry + opencode session/retry 择优：门控纯函数、
 * 事件延迟同源、取消感知等待单点。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.cancel,
  nextpas.core.thread.intf,
  nextpas.core.time,
  nextpas.core.async.cancellation,
  nextpas.core.agent.retry,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.runtime.retry,
  code888.runtime.ops,
  code888.runtime.hosts,
  code888.runtime.subagent;

var
  T: TTestSuite;

procedure TestDefaults;
var
  R: TRuntimeRetry;
  P: TRetryPolicy;
begin
  R := TRuntimeRetry.Create;
  try
    CheckEqual(Int64(2), Int64(R.MaxRetries), 'default max 2');
    CheckEqual(Int64(2000), R.InitialDelayMs, 'default initial');
    CheckEqual(Int64(30000), R.MaxDelayMs, 'default max delay');
    P := R.BuildPolicy;
    CheckEqual(Int64(3), Int64(P.MaxAttempts), 'attempts max+1');
    R.SetPolicy(-1, -5, -9);
    CheckEqual(Int64(0), Int64(R.MaxRetries), 'neg max clamps');
    CheckEqual(Int64(0), R.InitialDelayMs, 'neg initial clamps');
    R.SetPolicy(3, 5000, 1000);
    CheckEqual(Int64(5000), R.MaxDelayMs, 'max raised to initial');
  finally
    R.Free;
  end;
end;

procedure TestBackoffBounds;
var
  R: TRuntimeRetry;
  A, B: Int64;
begin
  R := TRuntimeRetry.Create;
  try
    A := R.BackoffMs(1);
    CheckTrue((A >= 1800) and (A <= 2200), 'attempt1 jitter 10pct');
    A := R.BackoffMs(2);
    CheckTrue((A >= 3600) and (A <= 4400), 'attempt2 doubles');
    B := R.BackoffMs(2);
    CheckEqual(A, B, 'deterministic same attempt');
    A := R.BackoffMs(10);
    CheckTrue((A >= 27000) and (A <= 30000), 'capped at max');
  finally
    R.Free;
  end;
end;

procedure TestRetryDelayHint;
var
  R: TRuntimeRetry;
  E: ELLMError;
  D: Int64;
begin
  R := TRuntimeRetry.Create;
  try
    E := ELLMError.CreateExRetry(lecRateLimited, 'HTTP 429', 999999);
    try
      CheckEqual(Int64(10000), R.RetryDelayMs(E, 1), 'huge hint clamped');
    finally
      E.Free;
    end;
    E := ELLMError.CreateExRetry(lecRateLimited, 'HTTP 429', 1500);
    try
      CheckEqual(Int64(1500), R.RetryDelayMs(E, 3), 'small hint honored');
    finally
      E.Free;
    end;
    E := ELLMError.CreateEx(lecRateLimited, 'HTTP 429');
    try
      D := R.RetryDelayMs(E, 3);
      CheckTrue((D >= 7200) and (D <= 8800),
        'no hint falls back to backoff');
    finally
      E.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TestGateShared;
var
  R: TRuntimeRetry;
  EOk, EBad, EText, EHint, ERate, ETrans: ELLMError;
  A: Integer;
begin
  R := TRuntimeRetry.Create;
  try
    R.SetPolicy(2, 2000, 30000);
    CheckTrue(RetryShouldRetry(True, 0, 2), 'gate open');
    CheckFalse(RetryShouldRetry(True, 2, 2), 'gate budget out');
    CheckFalse(RetryShouldRetry(False, 0, 2), 'gate nonretryable');
    CheckTrue(RetryShouldRetryFold(True, 0, 2), 'fold open');
    CheckFalse(RetryShouldRetryFold(True, 2, 2), 'fold budget out');
    CheckFalse(RetryShouldRetryFold(False, 0, 2), 'fold clean');
    EOk := ELLMError.CreateEx(lecTransport, 'transport boom');
    try
      EBad := ELLMError.CreateEx(lecOther, 'boom');
      try
        CheckTrue(R.ShouldRetry(EOk, 0), 'method retryable');
        CheckFalse(R.ShouldRetry(EOk, 2), 'method budget');
        CheckFalse(R.ShouldRetry(EBad, 0), 'method terminal');
        { R918 负控：终端码 + message 含 'timed out' 绝不可重试
          （旧 ErrorRetryable 文本嗅探会误判 True，烧预算掩盖认证失败）。 }
        EText := ELLMError.CreateEx(lecUnauthorized,
          'HTTP 401: upstream timed out');
        try
          CheckFalse(R.ShouldRetry(EText, 0),
            'terminal code + timeout text must NOT retry');
        finally
          EText.Free;
        end;
        { R918 负控：终端码带 RetryAfter hint 也不能变成可重试
          （Retry-After 只决定等多久，不是可重试资格）。 }
        EHint := ELLMError.CreateExRetry(lecOther, 'HTTP 400: bad request',
          1000);
        try
          CheckFalse(R.ShouldRetry(EHint, 0),
            'terminal code + retry-after hint must NOT retry');
        finally
          EHint.Free;
        end;
        { R918 正控：429/transport 带 hint 或 timeout 文面仍应重试
          （纯类型判据不误伤瞬态错误）。 }
        ERate := ELLMError.CreateExRetry(lecRateLimited,
          '429 slow down', 1500);
        try
          CheckTrue(R.ShouldRetry(ERate, 0),
            'rate-limited with retry-after stays retryable');
        finally
          ERate.Free;
        end;
        ETrans := ELLMError.CreateEx(lecTransport,
          'connect timed out');
        try
          CheckTrue(R.ShouldRetry(ETrans, 0),
            'transport with timeout text stays retryable');
        finally
          ETrans.Free;
        end;
        CheckFalse(R.ShouldRetry(nil, 0), 'method nil safe');
        CheckTrue(R.ShouldRetryFold(True, 0), 'fold method open');
        CheckFalse(R.ShouldRetryFold(True, 2), 'fold method budget');
        CheckFalse(R.ShouldRetryFold(False, 0), 'fold method clean');
        for A := 0 to 3 do
        begin
          CheckEqual(Ord(R.ShouldRetry(EOk, A)),
            Ord(RetryShouldRetry(R.ErrorRetryable(EOk), A, R.MaxRetries)),
            'method delegates to free fn ' + IntToStr(A));
          CheckEqual(Ord(R.ShouldRetryFold(True, A)),
            Ord(RetryShouldRetryFold(True, A, R.MaxRetries)),
            'fold delegates ' + IntToStr(A));
        end;
      finally
        EBad.Free;
      end;
    finally
      EOk.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TestWaitShared;
var
  R: TRuntimeRetry;
  View: IAsyncCancellationToken;
begin
  R := TRuntimeRetry.Create;
  try
    CheckFalse(RetryWait(nil, 100), 'nil token no wait');
    CheckFalse(R.WaitForRetry(nil, 100), 'method nil no wait');
    CheckFalse(RetryWait(nil, 0), 'nil zero no wait');
    CheckFalse(RetryWait(nil, -5), 'nil negative no wait');
    View := TTurnCancelAsyncView.Create(nil);
    View.Cancel;
    CheckTrue(RetryWait(View, 50), 'cancelled short-circuits');
    CheckTrue(R.WaitForRetry(View, 50), 'method cancelled');
    View := nil;
  finally
    R.Free;
  end;
end;

procedure TestCancelViewDelegatesSingleSource;
var
  CS: ICancellationSource;
  View, Child: IAsyncCancellationToken;
begin
  { K2.4a: 薄包装经真实源端到端——源侧取消经视图可见；子令牌共享源；
    无限等待走源事件（预取消下即时 True，不轮询空转） }
  CS := CreateCancellationSource;
  View := TTurnCancelAsyncView.Create(CS.Token);
  CheckFalse(View.IsCancelled, 'not cancelled initially');
  CS.Cancel;
  CheckTrue(View.IsCancelled, 'source cancel visible via view');
  CheckTrue(View.WaitForCancel(0), 'infinite wait wakes on source cancel');
  CheckTrue(View.WaitForCancel(50), 'finite wait sees cancel');
  Child := View.CreateChildToken;
  CheckTrue(Child.IsCancelled, 'child shares source cancel');
  View := nil;
  Child := nil;
end;

{ R-series T-PR7：RateLimit 明细进事件载荷。有则 `rl_<name>` 落载荷，无则缺席
  （不臆造）；空明细数组与旧 AppendRetryEvent 同形。 }
procedure TestRetryEventDetail;
var
  R: TRuntimeRetry;
  Sess: TSession;
  E: ELLMError;
  N0: Integer;
  P: string;
begin
  R := TRuntimeRetry.Create;
  try
    Sess := TSession.Create('retry-detail');
    try
      R.BindSession(Sess);
      E := ELLMError.CreateExRetry(lecRateLimited, 'HTTP 429', 1200);
      try
        N0 := Sess.EventCount;
        R.AppendRetryEventDetail(E, 1, 2, 1200,
          ['limit=requests', 'remaining=0', 'reset=60']);
        CheckEqual(Int64(N0 + 1), Int64(Sess.EventCount), 'detail event');
        P := string(Sess.GetEvent(Sess.EventCount - 1).Payload);
        CheckTrue(Pos('"rl_limit":"requests"', P) > 0, 'rl limit');
        CheckTrue(Pos('"rl_remaining":"0"', P) > 0, 'rl remaining');
        CheckTrue(Pos('"rl_reset":"60"', P) > 0, 'rl reset');
        R.AppendRetryEventDetail(E, 1, 2, 1200, []);
        P := string(Sess.GetEvent(Sess.EventCount - 1).Payload);
        CheckTrue(Pos('"rl_', P) = 0, 'absent not fabricated');
      finally
        E.Free;
      end;
    finally
      Sess.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TestEmitEvent;
var
  R: TRuntimeRetry;
  Sess: TSession;
  E: ELLMError;
  D, Expect: Int64;
  N0: Integer;
begin
  R := TRuntimeRetry.Create;
  try
    R.SetPolicy(2, 2000, 30000);
    E := ELLMError.CreateEx(lecTransport, 'transport boom');
    try
      D := R.EmitRetry(E, 1);
      Expect := R.RetryDelayMs(E, 1);
      CheckEqual(Expect, D, 'emit returns delay');
      CheckEqual('', R.Note, 'nil session no note');
      Sess := TSession.Create('retry-emit');
      try
        R.BindSession(Sess);
        N0 := Sess.EventCount;
        D := R.EmitRetry(E, 1);
        CheckTrue(R.Note <> '', 'note set');
        CheckEqual(Int64(N0 + 1), Int64(Sess.EventCount), 'retry event');
        D := R.EmitStreamRetry('boom', 1);
        CheckEqual(R.BackoffMs(1), D, 'stream emit returns backoff');
        CheckEqual(Int64(N0 + 2), Int64(Sess.EventCount), 'stream event');
        R.ClearNote;
        CheckEqual('', R.Note, 'cleared');
      finally
        Sess.Free;
      end;
    finally
      E.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TestHostsBaseFive;
var
  R: TRuntimeRetry;
  Shared: THostShared;
  SubH: TRuntimeSubagentHost;
  ReqH: TRuntimeRequestHost;
  E: ELLMError;
  Sess: TSession;
  N0: Integer;
begin
  R := TRuntimeRetry.Create;
  try
    R.SetPolicy(2, 2000, 30000);
    Shared := Default(THostShared);
    Shared.Retry := R;
    SubH := TRuntimeSubagentHost.Create(Shared, nil);
    ReqH := TRuntimeRequestHost.Create(Shared, nil);
    try
      CheckEqual(Int64(R.MaxRetries), Int64(SubH.ProviderMaxRetries),
        'sub max via base');
      CheckEqual(Int64(R.MaxRetries), Int64(ReqH.RetryMaxRetries),
        'req max via base');
      CheckTrue(SubH.RetryExecutor = R, 'sub same executor');
      CheckTrue(ReqH.RetryExecutor = R, 'req same executor');
      CheckTrue(ReqH.RetryMgr = R, 'req mgr identity');
      E := ELLMError.CreateEx(lecTransport, 'transport boom');
      try
        CheckEqual(Ord(R.ErrorRetryable(E)),
          Ord(SubH.ErrorRetryable(E)), 'sub retryable via base');
        CheckEqual(Ord(R.ErrorRetryable(E)),
          Ord(ReqH.RetryIsRetryable(E)), 'req retryable via base');
        CheckEqual(R.RetryDelayMs(E, 1), SubH.RetryDelayMs(E, 1),
          'sub delay via base');
        CheckEqual(R.RetryDelayMs(E, 1), ReqH.RetryDelayFor(E, 1),
          'req delay via base');
        CheckEqual(R.BackoffMs(2), SubH.BackoffMs(2), 'sub backoff base');
        CheckEqual(R.BackoffMs(2), ReqH.RetryBackoffFor(2),
          'req backoff base');
        Sess := TSession.Create('retry-hosts');
        try
          R.BindSession(Sess);
          N0 := Sess.EventCount;
          SubH.StreamRetryEvent('t-sub', 1, 2, 10);
          CheckEqual(Int64(N0 + 1), Int64(Sess.EventCount), 'sub event');
          ReqH.RetryStreamEvent('t-req', 1, 2, 10);
          CheckEqual(Int64(N0 + 2), Int64(Sess.EventCount), 'req event');
          SubH.StreamResumed;
          CheckEqual('', R.Note, 'sub resumed clears');
          ReqH.RetryStreamEvent('t-req2', 1, 2, 10);
          ReqH.RetryResumed;
          CheckEqual('', R.Note, 'req resumed clears');
        finally
          Sess.Free;
        end;
        R.BindSession(nil);
      finally
        E.Free;
      end;
    finally
      ReqH.Free;
      SubH.Free;
    end;
    Shared.Retry := nil;
    SubH := TRuntimeSubagentHost.Create(Shared, nil);
    try
      CheckEqual(Int64(0), Int64(SubH.ProviderMaxRetries), 'nil retry 0');
      CheckFalse(SubH.ErrorRetryable(nil), 'nil safe');
      CheckEqual(Int64(0), SubH.RetryDelayMs(nil, 1), 'nil delay 0');
      CheckEqual(Int64(0), SubH.BackoffMs(1), 'nil backoff 0');
      SubH.StreamRetryEvent('x', 1, 1, 1);
      SubH.StreamResumed;
    finally
      SubH.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TestMainSubParity;
var
  R: TRuntimeRetry;
  Shared: THostShared;
  SubH: TRuntimeSubagentHost;
  EOk, EBad: ELLMError;
  A: Integer;
begin
  R := TRuntimeRetry.Create;
  try
    R.SetPolicy(2, 2000, 30000);
    Shared := Default(THostShared);
    Shared.Retry := R;
    SubH := TRuntimeSubagentHost.Create(Shared, nil);
    try
      EOk := ELLMError.CreateEx(lecTransport, 'transport boom');
      try
        EBad := ELLMError.CreateEx(lecOther, 'boom');
        try
          for A := 0 to 2 do
          begin
            CheckEqual(Ord(R.ShouldRetry(EOk, A)),
              Ord(RetryShouldRetry(SubH.ErrorRetryable(EOk), A,
                SubH.ProviderMaxRetries)), 'main/sub gate ' + IntToStr(A));
            CheckEqual(Ord(R.ShouldRetry(EBad, A)),
              Ord(RetryShouldRetry(SubH.ErrorRetryable(EBad), A,
                SubH.ProviderMaxRetries)), 'main/sub terminal ' +
              IntToStr(A));
          end;
        finally
          EBad.Free;
        end;
      finally
        EOk.Free;
      end;
    finally
      SubH.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TestOpsMcpTickNilSkip;
begin
  OpsMcpTick(nil, 0);
  CheckTrue(True, 'nil store skips');
end;

begin
  T := TTestSuite.Create('retry');
  T.Test('defaults and policy', @TestDefaults);
  T.Test('backoff bounds deterministic', @TestBackoffBounds);
  T.Test('retry delay hint clamp', @TestRetryDelayHint);
  T.Test('gate shared free fn and method', @TestGateShared);
  T.Test('cancel-aware wait single source', @TestWaitShared);
  T.Test('cancel view delegates single source', @TestCancelViewDelegatesSingleSource);
  T.Test('emit event and note', @TestEmitEvent);
  T.Test('R retry event rate-limit detail', @TestRetryEventDetail);
  T.Test('hosts five via base shared executor', @TestHostsBaseFive);
  T.Test('main sub parity', @TestMainSubParity);
  T.Test('ops mcp tick nil skips', @TestOpsMcpTickNilSkip);
  if not T.Run then
    Halt(1);
end.
