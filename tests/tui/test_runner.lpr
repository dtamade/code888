program test_runner;
{$mode objfpc}{$H+}
uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.test.check,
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
    CheckEqual(Int64(1), Int64(F.Cnt), 'dirty merges to one launch');
  finally
    R.Free;
    F.Free;
  end;
end;

begin
  T := TTestSuite.Create('runner');
  T.Test('dirty merges', @TestDirtyMerge);
  if not T.Run then
    Halt(1);
end.
