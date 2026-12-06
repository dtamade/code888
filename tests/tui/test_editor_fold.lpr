program test_editor_fold;

{ T5.2 editor fold gate: indent/marker generation, toggle/open, viewport
  projection, sticky header, gutter marker/key routing, nav-state persistence,
  and edit-delta adjustment. Kept separate from test_foldpersist (left tree). }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  nextpas.core.text.fold,
  nextpas.core.tui.widget.input_editor,
  code888.version,
  code888.tui.port,
  code888.tui.app,
  code888.tui.syntax,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.editor,
  code888.tui.editor.fold,
  code888.tui.editor.navstate,
  code888.tui.session.editor,
  tuitest.rowasstring;

var
  T: TTestSuite;

const
  kNested =
    'if x:'#10 +
    '    if y:'#10 +
    '        a'#10 +
    '    b'#10 +
    'z';

function FindFoldAt(LEd: TEditorFile; ARow: Integer): TFoldRange;
var
  LI: Integer;
begin
  Result.StartRow := -1;
  Result.EndRow := -1;
  Result.Collapsed := False;
  Result.Kind := fkManual;
  for LI := 0 to LEd.Fold.Count - 1 do
    if LEd.Fold.RangeAt(LI).StartRow = ARow then
      Exit(LEd.Fold.RangeAt(LI));
end;

procedure TestIndentFolds;
var
  LEd: TEditorFile;
  R: TFoldRange;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('fold-nested.txt', kNested, lgNone), 'nested opens');
    CheckEqual(Int64(2), Int64(LEd.Fold.Count), 'two indent folds');
    R := FindFoldAt(LEd, 0);
    CheckEqual(Int64(4), Int64(R.EndRow), 'outer fold end');
    R := FindFoldAt(LEd, 1);
    CheckEqual(Int64(3), Int64(R.EndRow), 'inner fold end');
    CheckTrue(LEd.Fold.HeaderMark(0) = fmOpen, 'outer open mark');
    CheckTrue(LEd.Fold.HeaderMark(1) = fmOpen, 'inner open mark');
    CheckTrue(LEd.Fold.CloseAt(0), 'close outer');
    CheckTrue(LEd.Fold.HeaderMark(0) = fmCollapsed, 'collapsed mark');
    CheckTrue(LEd.Fold.HiddenAt(2), 'inner row hidden by outer');
    CheckFalse(LEd.Fold.HiddenAt(0), 'header visible');
    CheckFalse(LEd.Fold.HiddenAt(4), 'end row visible');
    CheckTrue(LEd.Fold.OpenAt(0), 'open outer');
    CheckFalse(LEd.Fold.HiddenAt(2), 'inner row visible again');
  finally
    LEd.Free;
  end;
end;

procedure TestMarkerFolds;
var
  LEd: TEditorFile;
  R: TFoldRange;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('fold-marker.txt',
      '// region A'#10 + 'a'#10 + '// endregion'#10 + 'b', lgNone),
      'marker opens');
    CheckEqual(Int64(1), Int64(LEd.Fold.Count), 'one marker fold');
    R := FindFoldAt(LEd, 0);
    CheckEqual(Int64(3), Int64(R.EndRow), 'marker end hides end marker');
    CheckTrue(R.Kind = fkMarker, 'marker kind');
    CheckTrue(LEd.Fold.CloseAt(0), 'close marker');
    CheckTrue(LEd.Fold.HiddenAt(2), 'endregion hidden');
  finally
    LEd.Free;
  end;
end;

procedure TestProjection;
var
  LEd: TEditorFile;
  LRows: array[0..15] of TEditorVisualRow;
  LCount, LRow, LSeg: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('fold-proj.txt', kNested, lgNone), 'projection opens');
    LEd.SetWrap(False);
    CheckTrue(LEd.Fold.CloseAt(0), 'close outer for projection');
    CheckEqual(Int64(2), Int64(LEd.Fold.VisibleRowCount(LEd.LineCount)),
      'two visible rows');
    LCount := LEd.LayoutViewport(80, 10, LRows);
    CheckEqual(Int64(2), Int64(LCount), 'viewport visible count');
    CheckEqual(Int64(0), Int64(LRows[0].Row), 'first visible is header');
    CheckEqual(Int64(4), Int64(LRows[1].Row), 'second visible is z');
    CheckTrue(LEd.RowAtVisual(1, 80, LRow, LSeg), 'row at visual 1');
    CheckEqual(Int64(4), Int64(LRow), 'visual 1 maps to row 4');
    CheckEqual(Int64(1), Int64(LEd.Fold.ProjectionRowOf(4)),
      'projection of row 4');
    CheckEqual(Int64(4), Int64(LEd.Fold.RowAtProjection(1, LEd.LineCount)),
      'row at projection 1');
  finally
    LEd.Free;
  end;
end;

procedure TestStickyPage;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LB: TBuffer;
  L: TTuiLayout;
  LStatus: TuiFileReadStatus;
  LFail: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 10), TCell(CELL_EMPTY));
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 10);
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('fold-sticky.txt', kNested, LStatus,
      System.Length(kNested), False, True, '', LFail), 'sticky opens');
    Ctl.Ed.SetWrap(False);
    { Open outer fold, scroll inside its body: top row 2, header 0 sticky. }
    CheckTrue(Ctl.Ed.ScrollPage(2, 3), 'scroll inside fold body');
    CheckEqual(Int64(2), Int64(Ctl.Ed.TopRow), 'top row inside body');
    CheckEqual(Int64(1), Int64(Ctl.Ed.Fold.StickyHeader(Ctl.Ed.TopRow)),
      'nearest sticky header row');
    Ctl.Render(LB, L);
    CheckTrue(Pos('if y:', LB.RowAsString(1)) > 0,
      'sticky header painted at body top');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestRenderGutter;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LB: TBuffer;
  L: TTuiLayout;
  LStatus: TuiFileReadStatus;
  LFail: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 10), TCell(CELL_EMPTY));
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 10);
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('fold-render.txt', kNested, LStatus,
      System.Length(kNested), False, True, '', LFail), 'render opens');
    Ctl.Ed.SetWrap(False);
    CheckTrue(Ctl.Ed.Fold.CloseAt(0), 'close for render');
    Ctl.Render(LB, L);
    CheckTrue(Pos('▸', LB.RowAsString(1)) > 0, 'collapsed marker in gutter');
    CheckTrue(Pos('z', LB.RowAsString(2)) > 0, 'hidden body skipped');
    CheckTrue(Pos('        a', LB.RowAsString(2)) = 0, 'hidden a absent');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestKeyRouting;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LStatus: TuiFileReadStatus;
  LFail: string;
  LEffects: array[0..7] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('fold-key.txt', kNested, LStatus,
      System.Length(kNested), False, True, '', LFail), 'key opens');
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.KeyOp(KeyCharEvent(Ord('b'), [kmAlt]).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'z prefix consumed');
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'za consumed');
    CheckTrue(Ctl.Ed.Fold.HeaderMark(0) = fmCollapsed, 'za collapsed');
    Ctl.KeyOp(KeyCharEvent(Ord('b'), [kmAlt]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('R'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.Fold.HeaderMark(0) = fmOpen, 'zR opened all');
  finally
    Ctl.Free;
  end;
end;

procedure TestPersistence;
var
  S, S2: TEditorNavState;
  LRows, LOut: TNavFoldRows;
  LJson, LErr: string;
begin
  EditorNavStateInit(S);
  CheckTrue(EditorNavFoldPut(S, '/x.pas', 'h1', [1, 4]), 'fold put');
  CheckTrue(EditorNavFoldGet(S, '/x.pas', 'h1', LOut), 'fold get hit');
  CheckEqual(Int64(2), Int64(System.Length(LOut)), 'fold get count');
  CheckEqual(Int64(1), Int64(LOut[0]), 'fold row 0');
  CheckEqual(Int64(4), Int64(LOut[1]), 'fold row 1');
  CheckFalse(EditorNavFoldGet(S, '/x.pas', 'h2', LOut), 'fold hash mismatch');
  CheckFalse(EditorNavFoldGet(S, '/y.pas', 'h1', LOut), 'fold path mismatch');
  LJson := EditorNavStateToJson(S);
  CheckTrue(EditorNavStateFromJson(LJson, S2, LErr), 'fold json parse');
  CheckTrue(EditorNavFoldGet(S2, '/x.pas', 'h1', LRows), 'fold json get');
  CheckEqual(Int64(2), Int64(System.Length(LRows)), 'fold json count');
end;

procedure TestPagePersistence;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LStatus: TuiFileReadStatus;
  LFail, LJson: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('fold-persist.txt', kNested, LStatus,
      System.Length(kNested), False, True, '', LFail), 'persist open 1');
    Ctl.Ed.SetWrap(False);
    CheckTrue(Ctl.Ed.Fold.CloseAt(0), 'persist close fold');
    Ctl.Close;                           { FoldPersist + FEd.Close }
    LJson := Ctl.NavStateJson;
    CheckTrue(Pos('"fold"', LJson) > 0, 'nav json carries fold');
    CheckTrue(Ctl.Open('fold-persist.txt', kNested, LStatus,
      System.Length(kNested), False, True, '', LFail), 'persist open 2');
    CheckTrue(Ctl.Ed.Fold.HeaderMark(0) = fmCollapsed,
      'fold restored from nav');
  finally
    Ctl.Free;
  end;
end;

procedure TestAdjust;
var
  LEd: TEditorFile;
  LSpan: TEditorEditSpan;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('fold-adjust.txt', 'pre'#10 + kNested, lgNone),
      'adjust opens');
    CheckTrue(LEd.Fold.CloseAt(1), 'adjust collapse outer');
    LSpan := Default(TEditorEditSpan);
    LSpan.Row := 0;
    LSpan.RemovedLines := 0;
    LSpan.InsertedLines := 2;
    LEd.Fold.Adjust(LSpan);
    CheckEqual(Int64(3), Int64(FindFoldAt(LEd, 3).StartRow),
      'fold shifted by insert');
  finally
    LEd.Free;
  end;
end;

begin
  T := TTestSuite.Create('tui editor fold (T5.2)');
  T.Test('indent folds', @TestIndentFolds);
  T.Test('marker folds', @TestMarkerFolds);
  T.Test('projection', @TestProjection);
  T.Test('sticky page', @TestStickyPage);
  T.Test('render gutter', @TestRenderGutter);
  T.Test('key routing', @TestKeyRouting);
  T.Test('persistence codec', @TestPersistence);
  T.Test('page persistence', @TestPagePersistence);
  T.Test('adjust', @TestAdjust);
  if not T.Run then
    Halt(1);
end.
