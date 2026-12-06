program test_editor_buffers;

{ T5.3 pure buffer registry gate: cap, LRU clean eviction, all-dirty refusal,
  activation/switch/remove, duplicate path, per-buffer view state. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.text.conv,
  code888.tui.editor.buffers;

var
  T: TTestSuite;

procedure TestTenBuffersAndCap;
var
  B: TEditorBufferList;
  LI: Integer;
  LEvicted: string;
begin
  B := TEditorBufferList.Create;
  try
    for LI := 0 to kEditorBufferCap - 1 do
    begin
      CheckEqual(Int64(LI), Int64(B.Add('/f' + IntToStr(LI) + '.pas', 'h' + IntToStr(LI),
        Int64(LI + 1), LEvicted)), 'add file ' + IntToStr(LI));
      CheckEqual('', LEvicted, 'no eviction under cap');
    end;
    CheckEqual(Int64(kEditorBufferCap), Int64(B.Count), 'cap reached');
    CheckEqual(Int64(kEditorBufferCap - 1), Int64(B.ActiveIndex), 'newest active');
    CheckEqual('/f9.pas', B.ActivePath, 'active path');
    { Cap+1 evicts LRU clean f0; new one active. }
    CheckEqual(Int64(kEditorBufferCap - 1), Int64(
      B.Add('/new.pas', 'hn', 100, LEvicted)), 'cap+1 index');
    CheckEqual('/f0.pas', LEvicted, 'LRU clean evicted');
    CheckEqual(Int64(kEditorBufferCap), Int64(B.Count), 'count stays cap');
    CheckEqual('/new.pas', B.ActivePath, 'new active');
    CheckEqual(Int64(-1), Int64(B.Find('/f0.pas')), 'evicted gone');
    CheckEqual(Int64(0), Int64(B.Find('/f1.pas')), 'f1 shifted to 0');
  finally
    B.Free;
  end;
end;

procedure TestTouchChangesLRU;
var
  B: TEditorBufferList;
  LI: Integer;
  LEvicted: string;
begin
  B := TEditorBufferList.Create;
  try
    for LI := 0 to kEditorBufferCap - 1 do
      B.Add('/f' + IntToStr(LI) + '.pas', 'h', Int64(LI + 1), LEvicted);
    { Touch f0; now f1 is the LRU. }
    CheckTrue(B.SwitchTo(0, 50), 'switch to f0');
    CheckEqual(Int64(kEditorBufferCap - 1), Int64(
      B.Add('/new.pas', 'hn', 60, LEvicted)), 'add after touch');
    CheckEqual('/f1.pas', LEvicted, 'touched f0 survives');
    CheckEqual(Int64(0), Int64(B.Find('/f0.pas')), 'f0 still present');
  finally
    B.Free;
  end;
end;

procedure TestAllDirtyRefuses;
var
  B: TEditorBufferList;
  LI: Integer;
  LEvicted: string;
begin
  B := TEditorBufferList.Create;
  try
    for LI := 0 to kEditorBufferCap - 1 do
      B.Add('/f' + IntToStr(LI) + '.pas', 'h', Int64(LI + 1), LEvicted);
    for LI := 0 to kEditorBufferCap - 1 do
      B.SetDirty(LI, True);
    CheckEqual(Int64(-1), Int64(B.Add('/new.pas', 'hn', 100, LEvicted)),
      'all dirty refuses');
    CheckEqual('', LEvicted, 'nothing evicted');
    CheckEqual(Int64(kEditorBufferCap), Int64(B.Count), 'count unchanged');
    CheckEqual('/f9.pas', B.ActivePath, 'active unchanged');
    { One clean candidate is enough again. }
    B.SetDirty(3, False);
    B.SetView(3, B.EntryAt(3).View);
    CheckTrue(B.Add('/new.pas', 'hn', 110, LEvicted) >= 0, 'clean allows');
    CheckEqual('/f3.pas', LEvicted, 'clean candidate evicted');
  finally
    B.Free;
  end;
end;

procedure TestSwitchRemove;
var
  B: TEditorBufferList;
  LI: Integer;
  LEvicted: string;
begin
  B := TEditorBufferList.Create;
  try
    for LI := 0 to 2 do
      B.Add('/f' + IntToStr(LI) + '.pas', 'h', Int64(LI + 1), LEvicted);
    CheckEqual(Int64(2), Int64(B.ActiveIndex), 'active last');
    CheckEqual(Int64(0), Int64(B.SwitchNext(10)), 'next wraps to 0');
    CheckEqual(Int64(2), Int64(B.SwitchPrev(11)), 'prev wraps to last');
    CheckTrue(B.SwitchTo(1, 12), 'switch to 1');
    CheckTrue(B.RemoveAt(0), 'remove f0');
    CheckEqual(Int64(0), Int64(B.ActiveIndex), 'active follows removed shift');
    CheckEqual('/f1.pas', B.ActivePath, 'active path after remove');
    CheckTrue(B.RemoveAt(0), 'remove active');
    CheckEqual(Int64(0), Int64(B.ActiveIndex), 'next becomes active');
    CheckEqual('/f2.pas', B.ActivePath, 'last remains');
    CheckTrue(B.RemoveAt(0), 'remove last');
    CheckEqual(Int64(-1), Int64(B.ActiveIndex), 'empty active');
    CheckEqual(Int64(-1), Int64(B.SwitchNext(20)), 'empty switch next');
  finally
    B.Free;
  end;
end;

procedure TestDuplicateAndViewState;
var
  B: TEditorBufferList;
  LView: TEditorBufferViewState;
  LEvicted: string;
  LIndex: Integer;
begin
  B := TEditorBufferList.Create;
  try
    LIndex := B.Add('/a.pas', 'ha', 1, LEvicted);
    B.Add('/b.pas', 'hb', 2, LEvicted);
    CheckEqual(Int64(0), Int64(B.Add('/a.pas', 'ha', 3, LEvicted)),
      'duplicate reuses index');
    CheckEqual(Int64(2), Int64(B.Count), 'duplicate not appended');
    CheckEqual('/a.pas', B.ActivePath, 'duplicate activates');
    B.SetDirty(0, True);
    LView := B.EntryAt(0).View;
    LView.CaretByte := 42;
    LView.AnchorByte := 7;
    LView.TopRow := 3;
    LView.TopSeg := 1;
    LView.Wrap := False;
    LView.ColOff := 5;
    SetLength(LView.FoldRows, 2);
    LView.FoldRows[0] := 2;
    LView.FoldRows[1] := 9;
    B.SetView(0, LView);
    CheckEqual(Int64(42), Int64(B.EntryAt(0).View.CaretByte), 'view caret');
    CheckEqual(Int64(7), Int64(B.EntryAt(0).View.AnchorByte), 'view anchor');
    CheckEqual(Int64(3), Int64(B.EntryAt(0).View.TopRow), 'view top');
    CheckEqual(Int64(2), Int64(System.Length(B.EntryAt(0).View.FoldRows)),
      'view folds');
    CheckTrue(B.EntryAt(0).Dirty, 'dirty kept');
    B.SetHash(0, 'hnew');
    CheckEqual('hnew', B.EntryAt(0).ContentHash, 'hash update');
  finally
    B.Free;
  end;
end;

procedure TestHundredSwitches;
const
  N = 100;
var
  B: TEditorBufferList;
  LI: Integer;
  LEvicted: string;
  LStart: UInt64;
  LElapsed: UInt64;
begin
  B := TEditorBufferList.Create;
  try
    for LI := 0 to 9 do
      B.Add('/f' + IntToStr(LI) + '.pas', 'h', Int64(LI), LEvicted);
    LStart := GetTickCount64;
    for LI := 1 to N do
      B.SwitchNext(Int64(LI));
    LElapsed := GetTickCount64 - LStart;
    WriteLn('switch100_total_ms=', LElapsed);
    CheckTrue(LElapsed <= 16, '100 switches budget (ms=' +
      IntToStr(LElapsed) + ')');
    CheckEqual(Int64(9), Int64(B.ActiveIndex), '100 switches land on 9');
  finally
    B.Free;
  end;
end;

begin
  T := TTestSuite.Create('tui editor buffers (T5.3)');
  T.Test('ten buffers and cap', @TestTenBuffersAndCap);
  T.Test('touch changes LRU', @TestTouchChangesLRU);
  T.Test('all dirty refuses', @TestAllDirtyRefuses);
  T.Test('switch/remove', @TestSwitchRemove);
  T.Test('duplicate and view state', @TestDuplicateAndViewState);
  T.Test('100 switches', @TestHundredSwitches);
  if not T.Run then
    Halt(1);
end.
