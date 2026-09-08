program test_input;
{$mode objfpc}{$H+}
uses nextpas.core.test, nextpas.core.tui.event, code888.tui.port, code888.tui.input, code888.tui.app;

procedure TestUcsSurrogate;
var S: string;
begin
  S := TuiUcsToUtf8($D800);
  CheckTrue(S = '?', 'surrogate -> ?');
  S := TuiUcsToUtf8($1F600);
  CheckTrue(Length(S)=4, '4byte');
end;

procedure TestUcsBeyondMax;
var S: string;
begin
  S := TuiUcsToUtf8($110000);
  CheckTrue(S = '?', '>10FFFF -> ? fail-closed');
  S := TuiUcsToUtf8($1FFFFF);
  CheckTrue(S = '?', 'large cp -> ?');
  S := TuiUcsToUtf8($10FFFF);
  CheckTrue(Length(S)=4, '10FFFF valid 4byte');
end;

procedure TestMapUnknown;
var K: TKeyEvent; M: TTuiInputMap;
begin
  K := Default(TKeyEvent);
  K.Code := kcF; K.F := 99; K.Modifiers := [];
  M := TuiMapKey(K, 24);
  CheckTrue(not M.Handled, 'unknown -> not handled fail-closed');
end;

procedure TestIncompleteCtrl;
var K: TKeyEvent; M: TTuiInputMap;
begin
  K.Code := kcChar; K.Ch := 3; K.Modifiers := [kmCtrl];
  M := TuiMapKey(K, 24);
  CheckTrue(M.Action=taCancel, 'ctrl-c 3');
  K.Ch := Ord('c'); M := TuiMapKey(K,24);
  CheckTrue(M.Action=taCancel, 'ctrl-c c');
end;

var Suite: TTestSuite;
begin
  Suite := TTestSuite.Create('tui-input-fail-closed');
  Suite.Test('UcsSurrogate', @TestUcsSurrogate);
  Suite.Test('UcsBeyondMax', @TestUcsBeyondMax);
  Suite.Test('MapUnknown', @TestMapUnknown);
  Suite.Test('IncompleteCtrl', @TestIncompleteCtrl);
  if not Suite.Run then Halt(1);
end.
