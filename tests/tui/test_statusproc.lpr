{ K103: command 型状态行——决策核注入式门测 + 真进程一发 }
program test_statusproc;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.test,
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

{ 7. 生产 exec 一发：真进程往返 + grok 退出码语义 }
procedure TestRealExecute;
var
  SText, SErr: string;
begin
  CheckTrue(StatusCmdExecute('echo status_cmd_ok', '/tmp', SText, SErr),
    'echo runs');
  CheckEqual('status_cmd_ok', SText, 'stdout captured');
  CheckEqual('', SErr, 'no error on success');

  CheckTrue(StatusCmdExecute('exit 3', '/tmp', SText, SErr),
    'exit 3 runs (report ok)');
  CheckEqual('', SText, 'no output');
  CheckEqual('exit 3', SErr, 'exit code surfaced');

  CheckTrue(StatusCmdExecute('printf ok; exit 3', '/tmp', SText, SErr),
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
    'head -c 70000 /dev/zero | tr "\0" "a"', '/tmp', SText, SErr),
    'runaway capped run completes');
  CheckTrue(System.Length(SText) <= kStatusCmdMaxBytes, 'capped to max bytes');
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
    R.Configure('echo threaded_ok', '/tmp', 3600);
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
  T.Test('real execute semantics (K103)', @TestRealExecute);
  T.Test('real capped output (K103)', @TestRealLargeOutput);
  T.Test('thread roundtrip (K103)', @TestThreadRoundtrip);
  if not T.Run then
    Halt(1);
end.
