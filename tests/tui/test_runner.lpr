program test_runner;
{$mode objfpc}{$H+}
uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.test.check,
  nextpas.core.time,
  nextpas.core.time.base,
  code888.hooks.runner;

type
  TFake = class
    Cnt: Integer;
    procedure Exec(const S: string);
  end;

procedure TFake.Exec(const S: string);
begin
  Inc(Cnt);
end;

type
  TFakeSleep = class
    Cnt: Integer;
    procedure Exec(const S: string);
  end;

procedure TFakeSleep.Exec(const S: string);
begin
  Inc(Cnt);
  TSleep.ForDuration(TDuration.FromMilliseconds(15));
end;

var
  T: TTestSuite;
  F: TFake;
  R: specialize TSingleSlotRunner<string>;

procedure TestDirtyMerge;
begin
  F := TFake.Create;
  R := specialize TSingleSlotRunner<string>.Create(@F.Exec);
  try
    R.Configure(10);
    R.RequestRefresh;
    R.RequestRefresh;
    R.Pump(0, True);
    // async runner: need to wait for worker
    // poll for up to 100ms
    if F.Cnt = 0 then
      TSleep.ForDuration(TDuration.FromMilliseconds(50));
    CheckEqual(Int64(1), Int64(F.Cnt), 'dirty merges to one launch');
  finally
    R.Free;
    F.Free;
  end;
end;

procedure TestPumpZeroBlocking;
var
  FS: TFakeSleep;
  RS: specialize TSingleSlotRunner<string>;
  t0, t1: UInt64;
  i: Integer;
begin
  FS := TFakeSleep.Create;
  RS := specialize TSingleSlotRunner<string>.Create(@FS.Exec);
  try
    RS.Configure(10);
    t0 := GetTickCount64;
    for i := 1 to 100 do
      RS.Pump(i * 0.016, True);
    t1 := GetTickCount64;
    CheckTrue((t1 - t0) < 5, '100 pumps <5ms');
    // ensure at least one exec eventually happened (async)
    TSleep.ForDuration(TDuration.FromMilliseconds(50));
    CheckTrue(FS.Cnt >= 1, 'at least one exec after pumps');
  finally
    RS.Free;
    FS.Free;
  end;
end;

begin
  T := TTestSuite.Create('runner');
  T.Test('dirty merges', @TestDirtyMerge);
  T.Test('Pump zero blocking 100 pumps <5ms', @TestPumpZeroBlocking);
  if not T.Run then
    Halt(1);
end.
