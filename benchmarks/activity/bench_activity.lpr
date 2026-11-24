{ MC3 活动视图纯基准（无 daemon/连接；连接面另刀）。

  取数：
    - activity.State.apply-text：单块文本 delta 的折叠成本（含锁外无锁状态机）
    - activity.State.apply-100k：10 万 delta（每 60k 换 attempt 避免单块 64KiB
      帽后全变 no-op；仍是有界状态机的真实吞吐）
    - activity.Inbox.10k：每连接 inbox 的 OnActivity+Drain（事件不溢出）
    - activity.Snapshot.copy：128 块快照深拷贝成本

  内存事实：活动状态有界 64KiB/块 + 256KiB/轮 + 128 块（见 runtime.activity）；
  本 bench 的 100k case 用于证明「10 万 delta 后保留量仍有界」，不打印 RSS
  （RSS 属进程级，噪声大；连接面基准再做进程级读数）。 }

program bench_activity;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch anonymousfunctions}
{$modeswitch functionreferences}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.bench,
  nextpas.core.bench.base,
  nextpas.core.os.env,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  code888.protocol.types,
  code888.runtime.activity,
  code888.server.activity;

var
  GSuite: IBenchSuite;
  GResults: IBenchResults;

function BenchMinDuration: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), Ms) and (Ms >= 1) then
    Result := TDuration.FromMilliseconds(Ms)
  else
    Result := TDuration.FromMilliseconds(100);
end;

function TextDelta(const AText: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkTextDelta;
  Result.Text := AText;
end;

procedure BenchStateApplyText(const ACtx: IBenchContext);
var
  S: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  Ok: Boolean;
  I: Integer;
begin
  ActivityBegin(S, 'bench', 'Inferring', E);
  D := TextDelta('0123456789abcdef');
  for I := 1 to 2000 do
    ActivityApplyDelta(S, D, E, Ok);
  BenchBlackBoxInt64(S.Snap.Seq);
  ACtx.SetBytes(2000 * 16);
end;

procedure BenchStateApply100K(const ACtx: IBenchContext);
var
  S: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  Ok: Boolean;
  I: Integer;
begin
  ActivityBegin(S, 'bench', 'Inferring', E);
  D := TextDelta('x');
  for I := 1 to 100000 do
  begin
    if (I mod 60000) = 1 then
      ActivityAttempt(S, (I div 60000) + 1, E);
    ActivityApplyDelta(S, D, E, Ok);
  end;
  BenchBlackBoxInt64(S.Snap.Seq + S.Snap.TotalBytes);
  ACtx.SetBytes(100000);
end;

procedure BenchInbox10K(const ACtx: IBenchContext);
var
  B: TActivityInbox;
  E, OutE: TActivityEvents;
  I: Integer;
  Reset: Boolean;
  Cur: Int64;
begin
  B := TActivityInbox.Create;
  try
    SetLength(E, 10000);
    for I := 0 to 9999 do
    begin
      E[I] := Default(TActivityEvent);
      E[I].TurnId := 'bench';
      E[I].Seq := I + 1;
      E[I].Kind := aekBlockAppend;
      E[I].Text := 'x';
    end;
    B.OnActivity(E);
    Cur := B.Drain(0, 256, OutE, Reset);
    BenchBlackBoxInt64(Cur);
    ACtx.SetBytes(10000);
  finally
    B.Free;
  end;
end;

procedure BenchSnapshotCopy(const ACtx: IBenchContext);
var
  S: TActivityState;
  E: TActivityEvents;
  D: TStreamDelta;
  Ok: Boolean;
  I: Integer;
  Snap: TActivitySnapshot;
begin
  ActivityBegin(S, 'bench', 'Inferring', E);
  D := TextDelta('y');
  for I := 1 to 128 do
  begin
    ActivityAttempt(S, I, E);
    ActivityApplyDelta(S, D, E, Ok);
  end;
  Snap := ActivitySnapshotOf(S);
  BenchBlackBoxInt64(Length(Snap.Blocks));
  ACtx.SetBytes(128 * 1);
end;

{$I ../bench_stats.inc}

begin
  GSuite := TBenchSuite.Create('activity');
  GSuite
    .SetMinDuration(BenchMinDuration)
    .SetMinSamples(10)
    .DisableMemoryTracking
    .Add('activity.State.apply-text', @BenchStateApplyText)
    .Add('activity.State.apply-100k', @BenchStateApply100K)
    .Add('activity.Inbox.10k', @BenchInbox10K)
    .Add('activity.Snapshot.copy', @BenchSnapshotCopy);
  GResults := GSuite.Run;
  DumpBenchStats(GResults);
  GResults := nil;
end.
