program test_dirty;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  code888.tui.dirty;

procedure TestNegativeNoOp;
var
  B: TBuffer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 5), CELL_EMPTY);
  try
    B.DirtyRows := 0;
    TuiMarkDirty(B, -1);
    CheckTrue(B.DirtyRows = 0, 'negative Y no dirty');
    TuiMarkDirty(B, -100);
    CheckTrue(B.DirtyRows = 0, 'large negative no dirty');
  finally
    B.Free;
  end;
end;

procedure TestGuard64;
var
  B: TBuffer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 80), CELL_EMPTY);
  try
    B.DirtyRows := 0;
    TuiMarkDirty(B, 0);
    CheckTrue((B.DirtyRows and QWord(1)) <> 0, '0 marks bit0');
    B.DirtyRows := 0;
    TuiMarkDirty(B, 63);
    CheckTrue((B.DirtyRows and (QWord(1) shl 63)) <> 0, '63 marks bit63');
    B.DirtyRows := 0;
    TuiMarkDirty(B, 64);
    CheckTrue(B.DirtyRows = 0, '64 beyond guard no dirty');
    TuiMarkDirty(B, 100);
    CheckTrue(B.DirtyRows = 0, '100 beyond guard no dirty');
  finally
    B.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui-dirty-guard');
  T.Test('negative Y no-op', @TestNegativeNoOp);
  T.Test('guard 0/63/64', @TestGuard64);
  if not T.Run then
    Halt(1);
end.
