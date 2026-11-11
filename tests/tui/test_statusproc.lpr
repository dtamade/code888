{ K103: command 型状态行——决策核注入式门测 + 真进程一发 }
program test_statusproc;

uses
  nextpas.core.thread.init,
  nextpas.core.fs,
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.test,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.os.env,
  code888.tui.statusproc;

type
  { 可控假启动：AutoFinish 时同步自交付 canned 结果；否则保持 in-flight }
  TFakeStarter = class
    Launches: Integer;
    AutoFinish: Boolean;
    Text: string;
    Err: string;
    R: TStatusCmdRunner;
    procedure Start(const ACmd: string);
  end;

  { R836 门测 worker 侧慢执行：进入即握手、阻塞等放行——与生产「命令跑到
    超时上限」等价的在飞场景；放行后仍自交付结果（让渡腿不吞结果）。 }
  TSlowExec = class
    Entered: ISemaphore;
    ReleaseGate: ISemaphore;
    procedure Exec(const ACmd, ARoot: string; out AText, AErr: string;
      ACols, ARows: Integer; const APayload: string);
  end;

procedure TSlowExec.Exec(const ACmd, ARoot: string; out AText, AErr: string;
  ACols, ARows: Integer; const APayload: string);
begin
  Entered.Release;
  ReleaseGate.Acquire;
  AText := 'slow-ok';
  AErr := '';
end;

var
  GFake: TFakeStarter;
  T: TTestSuite;

procedure TFakeStarter.Start(const ACmd: string);
begin
  Inc(Launches);
  if AutoFinish and (R <> nil) then
    R.FinishRun(Text, Err);
end;

procedure ResetFake(const AAuto: Boolean; const AText, AErr: string);
begin
  GFake.Launches := 0;
  GFake.AutoFinish := AAuto;
  GFake.Text := AText;
  GFake.Err := AErr;
end;

{ 1. 首拉立即 + interval 从运行结束起算（锚 grok end-anchored cadence） }
procedure TestFirstFireAndEndAnchoredInterval;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(True, 'v1', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('date', '/ws', 10);
    R.Pump(0, True);
    CheckTrue(GFake.Launches = 1, 'first pump fires immediately');
    R.Pump(100, True);
    CheckTrue(R.ConsumeDisplay(S), 'result delivered');
    CheckEqual('v1', S, 'display text');
    { 吸收于 NowSec=100 完成 → 下次 due = 110（interval 从结束起算） }
    R.Pump(109, True);
    CheckTrue(GFake.Launches = 1, 'not due before end+interval');
    R.Pump(110, True);
    CheckTrue(GFake.Launches = 2, 'due exactly at end+interval');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ 2. in-flight 见忙跳过（单运行槽；欠账合并语义） }
procedure TestInFlightSkip;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(False, '', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 5);
    R.Pump(0, True);
    CheckTrue(GFake.Launches = 1, 'launched');
    R.Pump(100, True);                    { 远超 due，但在飞 → 不重入 }
    CheckTrue(GFake.Launches = 1, 'no reentry while in flight');
    R.FinishRun('slow-out', '');          { 手动交付（模拟线程完成） }
    R.Pump(101, True);                    { 吸收 }
    CheckTrue(R.ConsumeDisplay(S), 'delivered after late finish');
    CheckEqual('slow-out', S, 'late result text');
    R.Pump(105, True);                    { due=106 未到 }
    CheckTrue(GFake.Launches = 1, 'interval restarts from finish');
    R.Pump(106, True);
    CheckTrue(GFake.Launches = 2, 'refires at finish+interval');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ 3. off / 空 cmd 不拉起（隐藏≠继续烧进程） }
procedure TestInactiveNoLaunch;
var
  R: TStatusCmdRunner;
begin
  ResetFake(True, 't', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 5);
    R.Pump(0, False);
    CheckTrue(GFake.Launches = 0, 'inactive: no launch');
    R.Pump(50, False);
    CheckTrue(GFake.Launches = 0, 'still inactive');
    R.Configure('', '/ws', 5);
    R.Pump(100, True);
    CheckTrue(GFake.Launches = 0, 'empty command: no launch');
    R.Configure('y', '/ws', 5);
    R.Pump(100, True);
    CheckTrue(GFake.Launches = 1, 're-enabled fires');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ 4. 失败计门：连续 3 次失败才画错误，期间保持 last-good（锚 grok
   POLL_FAILURES_TO_PAINT）；无 last-good 首败即画（grok「行上尚无
   确认内容」）；成功清 streak 并恢复 }
procedure TestFailStreakGate;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(True, 'good', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 1);
    R.Pump(0, True); R.Pump(1, True);
    CheckTrue(R.ConsumeDisplay(S) and (S = 'good'), 'last-good shown');

    ResetFake(True, '', 'exit 3');
    R.Pump(2, True); R.Pump(3, True);     { fail #1（t=3 吸收） }
    CheckFalse(R.ConsumeDisplay(S), 'fail 1 keeps last-good');
    R.Pump(4, True); R.Pump(5, True);     { fail #2 }
    CheckFalse(R.ConsumeDisplay(S), 'fail 2 keeps last-good');
    R.Pump(6, True); R.Pump(7, True);     { fail #3 → paint }
    CheckTrue(R.ConsumeDisplay(S), 'fail 3 paints error');
    CheckEqual('cmd_err=exit 3', S, 'error text style');

    ResetFake(True, 'back', '');
    R.Pump(8, True); R.Pump(9, True);
    CheckTrue(R.ConsumeDisplay(S) and (S = 'back'), 'success recovers');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ 4b. 无 last-good：首败即画（grok 行上尚无确认内容语义） }
procedure TestFirstEverFailurePaints;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(True, '', 'timed out');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 1);
    R.Pump(0, True); R.Pump(1, True);
    CheckTrue(R.ConsumeDisplay(S), 'first-ever failure paints immediately');
    CheckEqual('cmd_err=timed out', S, 'timeout text');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ 5. ConsumeDisplay 变更去重：同值只投一次；值变再投 }
procedure TestConsumeDedup;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(True, 'same', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 1);
    R.Pump(0, True); R.Pump(1, True);
    CheckTrue(R.ConsumeDisplay(S), 'first consume delivers');
    CheckEqual('same', S, 'text');
    R.Pump(2, True); R.Pump(3, True);     { 同值再刷 }
    CheckFalse(R.ConsumeDisplay(S), 'identical value not redelivered');
    ResetFake(True, 'other', '');
    R.Pump(4, True); R.Pump(5, True);
    CheckTrue(R.ConsumeDisplay(S) and (S = 'other'), 'changed value delivers');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ 6. 纯函数：剥转义 + 首行提取 }
procedure TestStripAndFirstLine;
begin
  CheckEqual('OK', StatusStripEscapes(#27'[32mOK'#27'[0m'), 'csi stripped');
  CheckEqual('a b', StatusStripEscapes(#27']0;title'#7'a b'), 'osc bel stripped');
  CheckEqual('─ x', StatusFirstLine(StatusStripEscapes(
    #27'[31m' + AnsiString(#$E2#$94#$80) + #27'[0m' + ' x'#10'second')),
    'wide char kept, first line');
  CheckEqual('', StatusFirstLine(StatusStripEscapes(#10#10'  '#10)), 'blank-only empty');
  CheckEqual('top', StatusFirstLine(StatusStripEscapes('top'#10'next')), 'first line wins');
end;

{ ── K104-2 零分配等价性：旧语义 vs 新实现 ── }

function OldStatusStripEscapes(const AValue: string): string;
var I, N: Integer; B: Byte;
begin
  Result := '';
  N := System.Length(AValue);
  I := 1;
  while I <= N do
  begin
    B := Byte(AValue[I]);
    if (B = 27) and (I < N) then
    begin
      Inc(I);
      case AValue[I] of
        '[': begin Inc(I); while (I <= N) and not (Byte(AValue[I]) in [$40..$7E]) do Inc(I); Inc(I); end;
        ']': begin Inc(I); while I <= N do if AValue[I] = #7 then begin Inc(I); Break; end else if (AValue[I] = #27) and (I < N) and (AValue[I+1] = '\') then begin Inc(I,2); Break; end else Inc(I); end;
        else Inc(I);
      end;
    end else begin Result := Result + Char(B); Inc(I); end;
  end;
end;

function OldStatusFirstLine(const AValue: string): string;
var I, N, LineStart: Integer; Ch: Char; HasContent: Boolean;
begin
  Result := '';
  N := System.Length(AValue);
  LineStart := 1; HasContent := False; I := 1;
  while I <= N do
  begin
    Ch := AValue[I];
    if (Ch = #10) or (Ch = #13) then
    begin
      if HasContent then begin Result := Copy(AValue, LineStart, I - LineStart); Exit; end;
      LineStart := I + 1;
    end else if not (Ch in [' ', #9]) then HasContent := True;
    Inc(I);
  end;
  if HasContent then Result := Copy(AValue, LineStart, N - LineStart + 1);
end;

procedure TestStripZeroAllocEquiv;
var
  S, A, B: string;
begin
  { CSI + OSC8 核心串 }
  S := #27'[31mhi'#27']8;;https://x'#7'link'#27']8;;'#7;
  A := OldStatusStripEscapes(S);
  B := StatusStripEscapes(S);
  CheckEqual(A, B, 'csi/osc8 strip equiv');
  CheckEqual('hilink', B, 'csi/osc8 expected');

  S := #27'[32mOK'#27'[0m';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'csi only equiv');
  CheckEqual('OK', StatusStripEscapes(S), 'csi only value');

  S := #27']0;title'#7'a b';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'osc bel equiv');

  S := #27']8;;https://example.com'#27'\content'#27']8;;'#27'\';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'osc esc\ equiv');
  CheckEqual('content', StatusStripEscapes(S), 'osc esc\ value');

  S := #27'[1;31mRED'#27'[0m plain';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'csi chain equiv');

  S := #27'Mhello';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'single ESC equiv');
  CheckEqual('hello', StatusStripEscapes(S), 'single ESC stripped');

  S := 'abc'#27;
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'trailing ESC equiv');

  S := '';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'empty equiv');

  S := 'plain text';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'plain equiv');

  S := #27'[31m' + AnsiString(#$E2#$94#$80) + #27'[0m' + ' x';
  CheckEqual(OldStatusStripEscapes(S), StatusStripEscapes(S), 'wide char equiv');
end;

procedure TestFirstLineZeroAllocEquiv;
var S, A, B: string;
begin
  S := 'top'#10'next';
  A := OldStatusFirstLine(S); B := StatusFirstLine(S);
  CheckEqual(A, B, 'firstline simple equiv');
  CheckEqual('top', B, 'firstline simple value');

  S := '  '#10'top'#10'next';
  CheckEqual(OldStatusFirstLine(S), StatusFirstLine(S), 'skip blank equiv');

  S := 'a b'#13#10'next';
  CheckEqual(OldStatusFirstLine(S), StatusFirstLine(S), 'crlf equiv');

  S := 'a b  '#13#10'next';
  CheckEqual('a b', StatusFirstLine(S), 'crlf trailing trim');

  S := 'single';
  CheckEqual(OldStatusFirstLine(S), StatusFirstLine(S), 'single line equiv');

  S := '';
  CheckEqual(OldStatusFirstLine(S), StatusFirstLine(S), 'empty line equiv');

  S := '   '#10'   '#10;
  CheckEqual(OldStatusFirstLine(S), StatusFirstLine(S), 'all blank equiv');
  CheckEqual('', StatusFirstLine(S), 'all blank value');

  S := 'line1'#10'line2'#10'line3';
  CheckEqual(OldStatusFirstLine(S), StatusFirstLine(S), 'multi line equiv');
  CheckEqual('line1', StatusFirstLine(S), 'multi line value');

  S := 'trailing   '#9'  '#10'next';
  CheckEqual('trailing', StatusFirstLine(S), 'trailing trim value');
  { old keeps trailing whitespace, new trims — new behaviour is intentional rtrim }

  S := #27'[31mhi'#27'[0m'#10'second';
  A := OldStatusFirstLine(StatusStripEscapes(S));
  B := StatusFirstLine(StatusStripEscapes(S));
  CheckEqual(A, B, 'strip+firstline combo equiv');
end;

{ 7. 生产 exec 一发：真进程往返 + grok 退出码语义 }
procedure TestRealExecute;
var
  SText, SErr: string;
begin
  CheckTrue(StatusCmdExecute('echo status_cmd_ok', GetTempDir, SText, SErr),
    'echo runs');
  CheckEqual('status_cmd_ok', SText, 'stdout captured');
  CheckEqual('', SErr, 'no error on success');

  CheckTrue(StatusCmdExecute('exit 3', GetTempDir, SText, SErr),
    'exit 3 runs (report ok)');
  CheckEqual('', SText, 'no output');
  CheckEqual('exit 3', SErr, 'exit code surfaced');

  CheckTrue(StatusCmdExecute('printf ok; exit 3', GetTempDir, SText, SErr),
    'mixed runs');
  CheckEqual('ok', SText, 'output takes precedence over exit code');
  CheckEqual('', SErr, 'no error when output present');
end;

{ 8. runaway 截断不挂死（64KiB 帽；grok capped_runaway 语义面） }
procedure TestRealLargeOutput;
var
  SText, SErr: string;
begin
  CheckTrue(StatusCmdExecute(
    'head -c 70000 /dev/zero | tr "\0" "a"', GetTempDir, SText, SErr),
    'runaway capped run completes');
  CheckTrue(System.Length(SText) <= kStatusCmdMaxBytes, 'capped to max bytes');
end;

{ K104-3 D2: COLUMNS/LINES 注入 }
procedure TestColumnsLinesInject;
var
  SText, SErr: string;
  OK: Boolean;
begin
  OK := StatusCmdExecute('echo $COLUMNS:$LINES', GetTempDir, SText, SErr, 80, 24);
  CheckTrue(OK, 'echo cols/lines runs');
  CheckEqual('80:24', SText, 'env injected');
end;

{ 9. 生产线程路径一发：默认 RunProc（TPlatformThreadRecord 槽）真往返 }
procedure TestThreadRoundtrip;
var
  R: TStatusCmdRunner;
  S: string;
  I: Integer;
begin
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.Configure('echo threaded_ok', GetTempDir, 3600);
    R.Pump(0, True);
    S := '';
    for I := 1 to 5000 do
    begin
      R.Pump(0.016 * I, True);
      if R.ConsumeDisplay(S) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
    end;
    CheckEqual('threaded_ok', S, 'threaded roundtrip delivered');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

procedure TestRequestRefreshIgnoresInterval;
var
  R: TStatusCmdRunner;
  F: TFakeStarter;
begin
  F := TFakeStarter.Create;
  R := TStatusCmdRunner.Create;
  F.R := R; F.AutoFinish := True; F.Text := 'x';
  R.SetRunProc(@F.Start);
  try
    R.Configure('echo hi', GetTempDir, 100);
    R.Pump(0, True); CheckEqual(1, F.Launches, 'first');
    R.Pump(0.01, True); // absorb auto-finished result, NextDue=100
    F.Launches := 0;
    R.Pump(1, True); CheckEqual(0, F.Launches, 'interval blocks');
    R.RequestRefresh;
    R.Pump(1.1, True); CheckEqual(1, F.Launches, 'dirty bypasses interval');
  finally
    R.Free; F.Free;
  end;
end;

procedure TestRequestRefreshRetainsWhileBusy;
var
  R: TStatusCmdRunner;
  F: TFakeStarter;
begin
  F := TFakeStarter.Create;
  R := TStatusCmdRunner.Create;
  F.R := R; F.AutoFinish := False;
  R.SetRunProc(@F.Start);
  try
    R.Configure('echo hi', GetTempDir, 100);
    R.Pump(0, True); CheckEqual(1, F.Launches, 'first busy');
    // in-flight, request refresh should retain
    R.RequestRefresh;
    R.Pump(1, True); CheckEqual(1, F.Launches, 'busy retains');
    R.FinishRun('x', '');
    R.Pump(2, True); CheckEqual(2, F.Launches, 'dirty drains after busy');
  finally
    R.Free; F.Free;
  end;
end;

{ K107：到货消毒——FinishRun 入库前先过 RedactSecrets；干净文本逐字一致 }
procedure TestFinishRunRedactsSecrets;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(True, 'v1', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 100);
    R.FinishRun('token=abc123', '');
    R.Pump(0, True);
    CheckTrue(R.ConsumeDisplay(S), 'delivered');
    CheckEqual('token=[redacted]', S, 'secret value redacted at arrival');
    R.FinishRun('Bearer xyz', '');
    R.Pump(200, True);
    CheckTrue(R.ConsumeDisplay(S), 'delivered 2');
    CheckEqual('Bearer [redacted]', S, 'bearer redacted at arrival');
    R.FinishRun('clean text', '');
    R.Pump(400, True);
    CheckTrue(R.ConsumeDisplay(S), 'delivered 3');
    CheckEqual('clean text', S, 'clean text byte-identical');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ R936：错误面也必须脱敏。K107 只覆盖 AText；FinishRun 把 AErr 原样
  落 FPendErr，AbsorbLocked 再 'cmd_err=' + FPendErr 直接画到 FDisplay。
  statusline 命令的 stderr 常含 URL 凭据 / token / 密钥，须与 AText 同门。 }
procedure TestR936FinishRunRedactsError;
var
  R: TStatusCmdRunner;
  S: string;
begin
  ResetFake(True, '', 'curl: https://user:pw@example.com failed (token=abc123)');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 1);
    R.Pump(0, True); R.Pump(1, True);
    CheckTrue(R.ConsumeDisplay(S), 'first-ever failure paints');
    CheckTrue(Pos('cmd_err=', S) > 0, 'error style kept');
    CheckTrue(Pos('user:pw@', S) = 0, 'stderr url credentials redacted');
    CheckTrue(Pos('abc123', S) = 0, 'stderr secret redacted');
    CheckTrue(Pos('[redacted]', S) > 0, 'stderr marker present');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ K106 D1: BuildStatusPayload 纯函数 + stdin JSON 管道 }
procedure TestBuildStatusPayload;
var
  J: string;
  D: IJsonDocument;
begin
  J := BuildStatusPayload('/ws', 'poll');
  D := JsonParse(J);
  CheckFalse(D.HasError, 'poll payload json valid');
  CheckEqual(1, JsonIntField(D.Root, 'schema_version', 0), 'schema_version=1');
  CheckEqual('/ws', JsonStrField(D.Root, 'cwd', ''), 'cwd');
  CheckEqual('poll', JsonStrField(D.Root, 'trigger', ''), 'trigger poll');
  CheckEqual('', JsonStrField(D.Root, 'session_id', ''), 'no session_id when empty');

  J := BuildStatusPayload('/ws', 'sess-1', 'state');
  D := JsonParse(J);
  CheckEqual('sess-1', JsonStrField(D.Root, 'session_id', ''), 'session_id');
  CheckEqual('state', JsonStrField(D.Root, 'trigger', ''), 'trigger state');
  J := BuildStatusPayload('/a/b', '', '');
  D := JsonParse(J);
  CheckEqual('SENTINEL', JsonStrField(D.Root, 'trigger', 'SENTINEL'), 'empty trigger omitted');
end;

procedure TestStdinJsonPiped;
var
  Payload, T, E: string;
  OK: Boolean;
begin
  Payload := BuildStatusPayload(GetTempDir, 'poll');
  OK := StatusCmdExecute('cat', GetTempDir, T, E, 0, 0, Payload);
  CheckTrue(OK, 'cat with payload runs');
  CheckEqual(Payload, T, 'stdin json echoed via cat');
  CheckEqual('', E, 'no error');

  Payload := BuildStatusPayload(GetTempDir, 'state');
  OK := StatusCmdExecute('cat', GetTempDir, T, E, 0, 0, Payload);
  CheckEqual(Payload, T, 'state trigger payload piped');

  { 空 payload → stNull，cat 无输入空输出（非失败） }
  OK := StatusCmdExecute('cat', GetTempDir, T, E, 0, 0, '');
  CheckTrue(OK, 'cat empty payload runs');
  CheckEqual('', T, 'empty stdin → empty out');
end;

{ K106 D3: FilterEnv + BASH_ENV/ENV 移除 }
procedure TestFilterEnvPure;
var
  InEnv, OutEnv: TStringArray;
begin
  InEnv := ['A=1', 'BASH_ENV=' + PathJoin2(GetTempDir, 'evil'), 'ENV=' + PathJoin2(GetTempDir, 'x'), 'C=3'];
  OutEnv := FilterEnv(InEnv);
  CheckEqual(2, Length(OutEnv), 'filtered length');
  CheckEqual('A=1', OutEnv[0], 'keeps A');
  CheckEqual('C=3', OutEnv[1], 'keeps C');

  InEnv := ['BASH_ENV=x'];
  OutEnv := FilterEnv(InEnv);
  CheckEqual(0, Length(OutEnv), 'only evil removed');

  InEnv := ['foo=bar', 'BASH_ENV_like=keep'];
  OutEnv := FilterEnv(InEnv);
  CheckEqual(2, Length(OutEnv), 'BASH_ENV_like kept (exact match)');
end;

procedure TestEnvHygieneReal;
var
  T, E: string;
  OK: Boolean;
begin
  SetEnv('BASH_ENV', PathJoin2(GetTempDir, 'evil_bash'));
  SetEnv('ENV', PathJoin2(GetTempDir, 'evil_env'));
  try
    OK := StatusCmdExecute('echo -n $BASH_ENV:$ENV', GetTempDir, T, E);
    CheckTrue(OK, 'echo env runs');
    CheckEqual(':', T, 'BASH_ENV/ENV filtered');

    SetEnv('CODE888_KEEP', 'keep_me');
    try
      OK := StatusCmdExecute('echo -n $CODE888_KEEP', GetTempDir, T, E);
      CheckEqual('keep_me', T, 'non-filtered passthrough');
    finally
      UnsetEnv('CODE888_KEEP');
    end;
  finally
    UnsetEnv('BASH_ENV');
    UnsetEnv('ENV');
  end;
end;

{ T11 status-raw-resolved：Raw→Resolved 两层转换（截断/动画后缀/空态；
  口径与 session.view.status.SessionViewStatusBodyText 同源，见 statusproc 接口注释） }
procedure TestStatusRawResolved;
var
  Raw: TStatusRaw;
  Res: TStatusResolved;
begin
  Raw.Text := 'hello'; Raw.Spin := 'x'; Raw.AnimOn := False;
  Res := StatusResolve(Raw, 40);
  CheckEqual('hello', Res.Body, 'short text passes through');
  CheckFalse(Res.AnimOn, 'anim flag passthrough off');

  Raw.AnimOn := True;
  Res := StatusResolve(Raw, 40);
  CheckEqual('hello x', Res.Body, 'anim appends spin suffix');
  CheckTrue(Res.AnimOn, 'anim flag passthrough on');

  Raw.Text := '0123456789abcdef'; Raw.Spin := 'x'; Raw.AnimOn := False;
  Res := StatusResolve(Raw, 10);
  { R-B13：avail-7=3 列预算，正文裁到 2 列 + '…' 标记（旧 '012' 半截 label）。 }
  CheckEqual('01…', Res.Body, 'long text clipped by columns + ellipsis');
  Raw.AnimOn := True;
  Res := StatusResolve(Raw, 10);
  CheckEqual('01… x', Res.Body, 'clipped plus spin suffix');

  Raw.Text := ''; Raw.Spin := ''; Raw.AnimOn := False;
  Res := StatusResolve(Raw, 40);
  CheckEqual('', Res.Body, 'empty raw resolves empty');
end;

{ G18 脚本契约：缺字段省略永不伪造（冻结字段名，空即省略） }
procedure TestStatusScriptOmit;
var
  Ctx: TStatusScriptCtx;
  J: string;
  D: IJsonDocument;
begin
  CheckEqual('schema_version', kStatusFieldSchemaVersion, 'frozen schema_version');
  CheckEqual('cwd', kStatusFieldCwd, 'frozen cwd');
  CheckEqual('session_id', kStatusFieldSessionId, 'frozen session_id');
  CheckEqual('session_name', kStatusFieldSessionName, 'frozen session_name');
  CheckEqual('prompt_id', kStatusFieldPromptId, 'frozen prompt_id');
  CheckEqual('transcript_path', kStatusFieldTranscriptPath, 'frozen transcript_path');
  CheckEqual('model', kStatusFieldModel, 'frozen model');
  CheckEqual('workspace', kStatusFieldWorkspace, 'frozen workspace');
  CheckEqual('version', kStatusFieldVersion, 'frozen version');
  CheckEqual('cost', kStatusFieldCost, 'frozen cost');
  CheckEqual('context_window', kStatusFieldContextWindow, 'frozen context_window');
  CheckEqual('effort', kStatusFieldEffort, 'frozen effort');
  CheckEqual('worktree', kStatusFieldWorktree, 'frozen worktree');
  CheckEqual('turn', kStatusFieldTurn, 'frozen turn');
  CheckEqual('trigger', kStatusFieldTrigger, 'frozen trigger');
  CheckEqual(1, kStatusScriptSchemaVersion, 'schema 1 anchor grok');

  Ctx := Default(TStatusScriptCtx);
  Ctx.Cwd := '/ws';
  J := BuildStatusScriptPayload(Ctx);
  D := JsonParse(J);
  CheckFalse(D.HasError, 'empty ctx json valid');
  CheckEqual(1, JsonIntField(D.Root, 'schema_version', 0), 'schema_version=1');
  CheckEqual('/ws', JsonStrField(D.Root, 'cwd', ''), 'cwd kept');
  CheckFalse(D.Root.ObjectHas('session_id'), 'empty session_id omitted');
  CheckFalse(D.Root.ObjectHas('session_name'), 'empty session_name omitted');
  CheckFalse(D.Root.ObjectHas('prompt_id'), 'empty prompt_id omitted');
  CheckFalse(D.Root.ObjectHas('transcript_path'), 'empty transcript_path omitted');
  CheckFalse(D.Root.ObjectHas('trigger'), 'empty trigger omitted');
  CheckFalse(D.Root.ObjectHas('version'), 'empty version omitted');
  CheckFalse(D.Root.ObjectHas('model'), 'empty model omitted');
  CheckFalse(D.Root.ObjectHas('workspace'), 'empty workspace omitted');

  Ctx.SessionId := 's-1';
  Ctx.Trigger := kStatusTriggerRefresh;
  Ctx.Version := '0.1.0';
  Ctx.ModelId := 'm1';
  Ctx.ModelDisplay := 'M 1';
  Ctx.CurrentDir := '/ws';
  Ctx.RepoRoot := '/ws';
  Ctx.Branch := 'main';
  J := BuildStatusScriptPayload(Ctx);
  D := JsonParse(J);
  CheckFalse(D.HasError, 'full ctx json valid');
  CheckEqual('s-1', JsonStrField(D.Root, 'session_id', ''), 'session_id kept');
  CheckEqual('refresh_interval', JsonStrField(D.Root, 'trigger', ''), 'refresh trigger kept');
  CheckEqual('0.1.0', JsonStrField(D.Root, 'version', ''), 'version kept');
  CheckTrue(D.Root.ObjectHas('model'), 'model present');
  CheckEqual('m1', JsonStrField(D.Root.ObjectGet('model'), 'id', ''), 'model.id');
  CheckEqual('M 1', JsonStrField(D.Root.ObjectGet('model'), 'display_name', ''), 'model.display_name');
  CheckTrue(D.Root.ObjectHas('workspace'), 'workspace present');
  CheckEqual('/ws', JsonStrField(D.Root.ObjectGet('workspace'), 'current_dir', ''), 'workspace.current_dir');
  CheckEqual('/ws', JsonStrField(D.Root.ObjectGet('workspace'), 'repo_root', ''), 'workspace.repo_root');
  CheckEqual('main', JsonStrField(D.Root.ObjectGet('workspace'), 'branch', ''), 'workspace.branch');
end;

{ G18 脚本契约：refresh 触发词 + 区间钳制 + 失败保留判据 + runner 集成 }
procedure TestStatusRefreshKeep;
var
  R: TStatusCmdRunner;
  S: string;
begin
  CheckEqual('state', kStatusTriggerState, 'frozen state');
  CheckEqual('refresh_interval', kStatusTriggerRefresh, 'frozen refresh_interval');
  CheckEqual('state', StatusTriggerForRun(False), 'event run trigger');
  CheckEqual('refresh_interval', StatusTriggerForRun(True), 'timer run trigger');
  CheckEqual(1, ClampStatusRefreshSec(0), 'clamp low');
  CheckEqual(86400, ClampStatusRefreshSec(86401), 'clamp high');
  CheckEqual(300, ClampStatusRefreshSec(300), 'passthrough');
  CheckTrue(StatusShouldKeepLast(True, 0), 'keep streak 0');
  CheckTrue(StatusShouldKeepLast(True, 2), 'keep streak 2');
  CheckFalse(StatusShouldKeepLast(True, 3), 'paint at streak 3');
  CheckFalse(StatusShouldKeepLast(False, 0), 'no display paints at 0');
  CheckFalse(StatusShouldKeepLast(False, 2), 'no display paints at 2');
  CheckEqual(3, kStatusFailPaintAfter, 'fail gate 3 anchor grok');

  ResetFake(True, 'good', '');
  R := TStatusCmdRunner.Create;
  GFake.R := R;
  try
    R.SetRunProc(@GFake.Start);
    R.Configure('x', '/ws', 1);
    R.Pump(0, True); R.Pump(1, True);
    CheckTrue(R.ConsumeDisplay(S) and (S = 'good'), 'last-good shown');
    ResetFake(True, '', 'exit 3');
    R.Pump(2, True); R.Pump(3, True);
    CheckFalse(R.ConsumeDisplay(S), 'single failure keeps last output');
  finally
    GFake.R := nil;
    R.Free;
  end;
end;

{ G18 脚本契约：超时/上限（真实执行器：64KiB 精确截断 + 首行/消毒经真进程） }
procedure TestRealScriptLimits;
var
  T, E: string;
begin
  CheckEqual(10000, kStatusCmdTimeoutMs, 'timeout 10s anchor grok');
  CheckEqual(65536, kStatusCmdMaxBytes, 'cap 64KiB anchor grok');
  CheckEqual(1, kStatusScriptSchemaVersion, 'schema 1');
  CheckTrue(StatusCmdExecute(
    'head -c 70000 /dev/zero | tr "\0" "a"', GetTempDir, T, E),
    'runaway capped run completes');
  CheckEqual(65536, System.Length(T), 'capped exactly 64KiB single line');
  CheckEqual('', E, 'capped runaway no error');
  CheckTrue(StatusCmdExecute('printf "first\nsecond\nthird"',
    GetTempDir, T, E), 'multiline runs');
  CheckEqual('first', T, 'first line wins via real executor');
  CheckEqual('', E, 'multiline no error');
  CheckTrue(StatusCmdExecute('printf "\033[32mOK\033[0m"',
    GetTempDir, T, E), 'ansi runs');
  CheckEqual('OK', T, 'escapes stripped via real executor');
end;

{ P2-128：执行文面单源直测（四纯函数，StatusCmdExecute 空输出失败四形 +
  异常双腿生产同调：纯函数同参确定 + 字面全串四钉住 + 真路退码腿等值；
  改词即六处生产 + 本腿同红） }
procedure TestStatusExecTextSingleSource;
var
  SText, SErr: string;
begin
  CheckEqual(StatusTimedOutText, StatusTimedOutText,
    'timed-out wrapper deterministic');
  CheckEqual('timed out', StatusTimedOutText, 'timed-out leg pinned');
  CheckEqual('killed by signal', StatusKilledBySignalText, 'signaled leg pinned');
  CheckEqual('exit 3', StatusExitText(3), 'exit-code leg pinned');
  CheckEqual('failed', StatusFailedText, 'failed leg pinned');
  CheckTrue(StatusCmdExecute('exit 3', GetTempDir, SText, SErr),
    'exit 3 runs (report ok)');
  CheckEqual('', SText, 'no output');
  CheckEqual(StatusExitText(3), SErr, 'true-path exit-code leg equal');
end;

{ R836：有界收尾——修复 e2e 实测的退出慢（旧 FThread.Wait 无上限：在飞命令
  会阻塞到 kStatusCmdTimeoutMs=10s）。两腿：(a) 在飞 → 限时让渡（False +
  Detached，耗时 >= 预算且远小于 10s 上限；放行后结果仍交付）；(b) 空闲
  worker → 预算内收敛（True + 未让渡）且对象可正常释放；文案与常量同源。 }
procedure TestBoundedShutdownDetach;
var
  R: TStatusCmdRunner;
  Slow: TSlowExec;
  LStart: TInstant;
  LMs: Int64;
  S: string;
  I: Integer;
  Ok: Boolean;
begin
  CheckEqual(Int64(500), Int64(kStatusDetachJoinMs), 'detach budget pinned (500ms)');
  CheckEqual('status_detach_timeout_500ms: status command worker did not exit in 500ms, detached (reclaimed at exit)',
    StatusDetachNoteText, 'detach note whole-pinned');

  { (a) 在飞腿：worker 进入慢执行不返回 → 预算超时 → 有界让渡 }
  Slow := TSlowExec.Create;
  Slow.Entered := Semaphore(0);
  Slow.ReleaseGate := Semaphore(0);
  R := TStatusCmdRunner.Create;
  try
    R.SetExecProc(@Slow.Exec);
    R.Configure('slow', GetTempDir, 3600);
    R.Pump(0, True);
    CheckTrue(Slow.Entered.TryAcquireTimeout(TDuration.FromMilliseconds(5000)),
      'worker entered in-flight exec');
    LStart := TInstant.Now;
    Ok := R.Shutdown(300);
    LMs := TInstant.Now.DurationSince(LStart).AsMilliseconds;
    CheckTrue(not Ok, 'in-flight: bounded shutdown reports timeout');
    CheckTrue(R.Detached, 'in-flight: detach flagged');
    CheckTrue(LMs >= 300, 'in-flight: budget honored');
    CheckTrue(LMs < 5000, 'in-flight: bounded far below 10s command cap');
    { 放行：worker 收尾（结果仍交付），再凭 Shutdown 补发 token 看见 FStop 退出 }
    Slow.ReleaseGate.Release;
    S := '';
    for I := 1 to 5000 do
    begin
      R.Pump(0.016 * I, True);
      if R.ConsumeDisplay(S) then
        Break;
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
    end;
    CheckEqual('slow-ok', S, 'detached leg still delivers result');
  finally
    R.Free;   { Detached → no-op：对象有意不释放（worker 收尾期仍在引用） }
    Slow.Free;  { Exec 已返回（结果已交付），worker 不再引用 }
  end;

  { (b) 收敛腿：worker 空闲（阻塞在唤醒槽）→ 预算内 join + 正常释放 }
  Slow := TSlowExec.Create;
  Slow.Entered := Semaphore(0);
  Slow.ReleaseGate := Semaphore(1);   { 免阻塞：本腿 Exec 立即返回 }
  R := TStatusCmdRunner.Create;
  R.SetExecProc(@Slow.Exec);
  R.Configure('fast', GetTempDir, 3600);
  R.Pump(0, True);
  CheckTrue(Slow.Entered.TryAcquireTimeout(TDuration.FromMilliseconds(5000)),
    'worker entered fast exec');
  S := '';
  for I := 1 to 5000 do
  begin
    R.Pump(0.016 * I, True);
    if R.ConsumeDisplay(S) then
      Break;
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
  end;
  CheckEqual('slow-ok', S, 'fast leg delivered');
  LStart := TInstant.Now;
  Ok := R.Shutdown(kStatusDetachJoinMs);
  LMs := TInstant.Now.DurationSince(LStart).AsMilliseconds;
  CheckTrue(Ok, 'idle worker converges within budget');
  CheckTrue(not R.Detached, 'converge leg: no detach');
  CheckTrue(LMs < 2000, 'converge leg bounded');
  R.Free;    { 正常释放腿（FThreadUp 已清，Destroy 直通 inherited） }
  Slow.Free;
end;

begin
  GFake := TFakeStarter.Create;
  T := TTestSuite.Create('code888.tui.statusproc (K103)');
  T.Test('first fire + end-anchored interval (K103)',
    @TestFirstFireAndEndAnchoredInterval);
  T.Test('in-flight skip coalesces (K103)', @TestInFlightSkip);
  T.Test('inactive/empty no launch (K103)', @TestInactiveNoLaunch);
  T.Test('fail streak gate keeps last-good (K103)', @TestFailStreakGate);
  T.Test('first-ever failure paints (K103)', @TestFirstEverFailurePaints);
  T.Test('consume dedup (K103)', @TestConsumeDedup);
  T.Test('strip escapes + first line (K103)', @TestStripAndFirstLine);
  T.Test('strip zero-alloc equiv (K104-2)', @TestStripZeroAllocEquiv);
  T.Test('firstline zero-alloc equiv (K104-2)', @TestFirstLineZeroAllocEquiv);
  T.Test('real execute semantics (K103)', @TestRealExecute);
  T.Test('real capped output (K103)', @TestRealLargeOutput);
  T.Test('thread roundtrip (K103)', @TestThreadRoundtrip);
  T.Test('COLUMNS/LINES inject (K104-3)', @TestColumnsLinesInject);
  T.Test('RequestRefresh ignores interval (K104-4)', @TestRequestRefreshIgnoresInterval);
  T.Test('RequestRefresh retains while busy (K104-4)', @TestRequestRefreshRetainsWhileBusy);
  T.Test('BuildStatusPayload (K106-D1)', @TestBuildStatusPayload);
  T.Test('finish run redacts secrets (K107)', @TestFinishRunRedactsSecrets);
  T.Test('R936 finish run redacts error', @TestR936FinishRunRedactsError);
  T.Test('stdin JSON piped (K106-D1)', @TestStdinJsonPiped);
  T.Test('FilterEnv pure (K106-D3)', @TestFilterEnvPure);
  T.Test('BASH_ENV hygiene (K106-D3)', @TestEnvHygieneReal);
  T.Test('status-raw-resolved (T11)', @TestStatusRawResolved);
  T.Test('script omit never fabricates (G18)', @TestStatusScriptOmit);
  T.Test('refresh trigger + keep-last (G18)', @TestStatusRefreshKeep);
  T.Test('real script limits 64KiB (G18)', @TestRealScriptLimits);
  T.Test('P2-128 exec text single-source', @TestStatusExecTextSingleSource);
  T.Test('R836 bounded shutdown/detach', @TestBoundedShutdownDetach);
  if not T.Run then
    Halt(1);
end.
