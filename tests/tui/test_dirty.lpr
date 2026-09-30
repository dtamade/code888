program test_dirty;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.input_editor,
  code888.tui.dirty,
  code888.tui.theme,
  code888.tui.session.view.anim,
  code888.tui.session.composer;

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

{ 显式集合：任意高度正确标记（旧 QWord 仅 ≤64 fast-path） }
procedure TestTallMark;
var
  S: TTuiDirtySet;
begin
  S := Default(TTuiDirtySet);
  TuiDirtyEnsure(S, 200);
  CheckTrue(System.Length(S.Words) = 4, '200 rows need 4 words');
  TuiDirtyEnsure(S, 200);
  CheckTrue(System.Length(S.Words) = 4, 'ensure idempotent (no realloc)');
  TuiDirtyEnsure(S, 10);
  CheckTrue(System.Length(S.Words) = 4, 'ensure never shrinks');
  TuiDirtyMark(S, 0);
  TuiDirtyMark(S, 63);
  TuiDirtyMark(S, 64);
  TuiDirtyMark(S, 100);
  TuiDirtyMark(S, 127);
  TuiDirtyMark(S, 128);
  TuiDirtyMark(S, 199);
  CheckTrue(TuiDirtyIsMarked(S, 0), '0 marked');
  CheckTrue(TuiDirtyIsMarked(S, 63), '63 marked');
  CheckTrue(TuiDirtyIsMarked(S, 64), '64 marked beyond QWord');
  CheckTrue(TuiDirtyIsMarked(S, 100), '100 marked');
  CheckTrue(TuiDirtyIsMarked(S, 127), '127 marked');
  CheckTrue(TuiDirtyIsMarked(S, 128), '128 marked');
  CheckTrue(TuiDirtyIsMarked(S, 199), '199 marked');
  CheckTrue(not TuiDirtyIsMarked(S, 1), '1 clean');
  CheckTrue(not TuiDirtyIsMarked(S, 65), '65 clean');
  CheckTrue(not TuiDirtyIsMarked(S, 150), '150 in-range clean');
  CheckTrue(not TuiDirtyIsMarked(S, 300), '300 beyond capacity clean');
  CheckTrue(System.Length(S.Words) = 4, 'read beyond capacity allocates nothing');
  CheckTrue(not TuiDirtyIsMarked(S, -1), 'negative never marked');
end;

{ 按需扩容 + 清零留容（稳态零分配复用证据） }
procedure TestTallGrowClear;
var
  S: TTuiDirtySet;
  LCap: Integer;
begin
  S := Default(TTuiDirtySet);
  CheckTrue(System.Length(S.Words) = 0, 'fresh set empty');
  TuiDirtyMark(S, 199);
  CheckTrue(TuiDirtyIsMarked(S, 199), '199 marked via growth');
  CheckTrue(not TuiDirtyIsMarked(S, 0), '0 still clean');
  LCap := System.Length(S.Words);
  CheckTrue(LCap = 4, '199 needs 4 words');
  TuiDirtyClear(S);
  CheckTrue(not TuiDirtyIsMarked(S, 199), 'clear drops 199');
  CheckTrue(System.Length(S.Words) = LCap, 'clear retains capacity (reuse)');
  TuiDirtyMark(S, -1);
  TuiDirtyMark(S, -100);
  CheckTrue(System.Length(S.Words) = LCap, 'negative marks allocate nothing');
end;

{ 全高度桥接：QWord fast-path（<64）+ 显式集合（任意行） }
procedure TestMarkDirtyFull;
var
  B: TBuffer;
  S: TTuiDirtySet;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 200), CELL_EMPTY);
  try
    S := Default(TTuiDirtySet);
    B.DirtyRows := 0;
    TuiMarkDirtyFull(B, S, 5);
    CheckTrue((B.DirtyRows and (QWord(1) shl 5)) <> 0, 'row5 sets QWord fast-path');
    CheckTrue(TuiDirtyIsMarked(S, 5), 'row5 in explicit set');
    B.DirtyRows := 0;
    TuiMarkDirtyFull(B, S, 64);
    CheckTrue(B.DirtyRows = 0, 'row64 leaves QWord fast-path untouched');
    CheckTrue(TuiDirtyIsMarked(S, 64), 'row64 in explicit set');
    TuiMarkDirtyFull(B, S, 199);
    CheckTrue(TuiDirtyIsMarked(S, 199), 'row199 in explicit set');
    CheckTrue(not TuiDirtyIsMarked(S, 198), 'row198 clean');
    TuiMarkDirtyFull(B, S, -1);
    CheckTrue(B.DirtyRows = 0, 'negative leaves QWord clean');
    CheckTrue(not TuiDirtyIsMarked(S, 1), 'negative marks nothing');
    TuiMarkDirtyFull(nil, S, 7);
    CheckTrue(not TuiDirtyIsMarked(S, 7), 'nil buffer marks nothing');
  finally
    B.Free;
  end;
end;

{ T2 C1：anim 窄口全高度权威——cursor 行 ≥64 时旧 QWord 口漏标，
  此处经 TuiMarkDirtyFull 显式集合记账（TuiDirtyIsMarked 读权威集）。 }
procedure TestAnimFullTallMarks;
var
  B: TBuffer;
  S: TTuiDirtySet;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 200), CELL_EMPTY);
  S := Default(TTuiDirtySet);
  try
    B.ClearDirtyRows;
    SessionViewMarkDirty(B, S, 100);
    CheckTrue(TuiDirtyIsMarked(S, 100), 'row100 marked via explicit set');
    CheckTrue(not TuiDirtyIsMarked(S, 101), 'row101 clean');
    SessionViewMarkDirty(B, S, 5);
    CheckTrue(TuiDirtyIsMarked(S, 5), 'row5 marked');
    CheckTrue((B.DirtyRows and QWord(1)) = 0, 'row5 caller prose only');
    SessionViewMarkDirty(nil, S, 7);
    CheckTrue(not TuiDirtyIsMarked(S, 7), 'nil buffer marks nothing');
    TuiDirtyClear(S);
    SessionViewMarkDirty(B, S, -1);
    CheckTrue(not TuiDirtyIsMarked(S, 0), 'negative marks nothing');
  finally
    B.Free;
  end;
end;

{ T2 C1b：composer 光标反转 cell 经同一窄口——高屏（≥64）光标行
  同样走全高度脏字（驱动真 SessionComposerRender，不重实现标脏逻辑）。 }
procedure TestComposerCursorTallMarks;
var
  B: TBuffer;
  Ed: IInputEditor;
  Th: TTuiTheme;
  Area: TRect;
  S: TTuiDirtySet;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 200), CELL_EMPTY);
  Ed := TInputEditor.New;
  Th := TuiThemeBuild(ttGrokNight);
  S := Default(TTuiDirtySet);
  try
    TuiDirtyClear(S);
    Area := TRect.Make(0, 100, 10, 1);
    SessionComposerRender(Ed, B, Area, Area, Th, S);
    CheckTrue(TuiDirtyIsMarked(S, 100), 'cursor row100 marked via composer path');
    CheckTrue(not TuiDirtyIsMarked(S, 101), 'row101 clean');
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
  T.Test('tall explicit set marks any height', @TestTallMark);
  T.Test('tall grow-on-demand and clear reuse', @TestTallGrowClear);
  T.Test('full bridge fast-path plus explicit set', @TestMarkDirtyFull);
  T.Test('anim narrow marks full height (T2 C1)', @TestAnimFullTallMarks);
  T.Test('composer cursor tall marks (T2 C1)', @TestComposerCursorTallMarks);
  if not T.Run then
    Halt(1);
end.
