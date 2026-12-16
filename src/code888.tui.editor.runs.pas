unit code888.tui.editor.runs;

{**
 * T3.2 L9 — 行内叠加 run 的构建（纯计算，输出到调用方缓冲）。
 *
 * `TEditorPageCtl.PaintLine` 每画一个视觉段，都要把三类叠加区间换算成本段
 * 的显示列 run：查找命中、诊断下划线、括号配对端。三者的输入形态一致
 * （行字节 + 视觉段字节区间 + 列区间 + 正文宽），此前各占一个页面方法并
 * 直接写页面的 `FHitRuns`/`FDiagRuns`/`FMatchRuns` 字段。
 *
 * 本单元把它们收拢为纯函数：入参是一帧的只读快照，出参是调用方提供的
 * 缓冲（`var` 数组 + 返回条数）。页面仍拥有缓冲生命周期与绘制，本单元
 * 不做任何 TBuffer 操作、不读主题、不做 IO。
 *
 * 列换算单源不变：所有字节 → 显示列的换算都走
 * `code888.tui.selection.RowDisplayColInSpanP`（T2.7 契约：从视觉段起算，
 * wrap 续行不重扫行首）；命中定位走 `code888.tui.editor.find`。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.rowrender,
  code888.tui.editor.find,
  code888.tui.editor.diagnostics;

type
  {** 括号配对端的帧快照：`Has` 为假时本行不产生配对 run。 }
  TEditorMatchSnapshot = record
    Has: Boolean;
    OpenRow, OpenOfs: Integer;
    CloseRow, CloseOfs: Integer;
  end;

{** 查找命中 run：把本视觉段覆盖到的命中换算成显示列区间。
    命中定位跟随 `ACurrent`（全局命中下标）以标出「本行当前命中」。 }
function BuildHitRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom, AByteTo,
  AColFrom, AColOff, ABodyW: Integer;
  AHits: PEditorFindHit; AHitCount, ACurrent: Integer;
  var ARuns: array of TTuiSelRun; out ACurrentInRow: Integer): Integer;

{** 诊断下划线 run：按严重度合并相邻区间后输出。 }
procedure BuildDiagRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom, AByteTo,
  AColFrom, AColOff, ABodyW: Integer;
  const ASpans: array of TEditorDiagnosticSpan;
  var ARuns: array of TTuiDiagRun; out ACount: Integer);

{** 括号配对端 run：本行只画配对的端点（各占 1 显示列）。 }
function BuildMatchRuns(ALine, ALen, AByteFrom, AByteTo, AColFrom, AColOff,
  ABodyW: Integer; AP: PAnsiChar; const ASnap: TEditorMatchSnapshot;
  var ARuns: array of TTuiSelRun): Integer;

implementation

uses
  code888.tui.selection;

function BuildHitRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom, AByteTo,
  AColFrom, AColOff, ABodyW: Integer;
  AHits: PEditorFindHit; AHitCount, ACurrent: Integer;
  var ARuns: array of TTuiSelRun; out ACurrentInRow: Integer): Integer;
var
  LI, LEnd, LFrom, LTo, LColFrom, LColTo, LMax: Integer;
  LHit: PEditorFindHit;
begin
  Result := 0;
  ACurrentInRow := -1;
  if (AHitCount <= 0) or (ALen <= 0) or (AByteTo <= AByteFrom) then
    Exit;
  LEnd := AStartByte + ALen;
  LMax := AColOff + ABodyW;
  LI := EditorFindFirstIntersectP(AHits, AHitCount, AStartByte);
  while LI < AHitCount do
  begin
    LHit := AHits + LI;
    if LHit^.Start >= LEnd then
      Break;
    LFrom := LHit^.Start - AStartByte;
    if LFrom < AByteFrom then
      LFrom := AByteFrom;
    LTo := LHit^.Start + LHit^.Len - AStartByte;
    if LTo > AByteTo then
      LTo := AByteTo;
    if LTo > LFrom then
    begin
      { T2.7：命中列从视觉段起算（wrap 深段不再从行首重扫）。 }
      LColFrom := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo, AColFrom,
        LFrom);
      LColTo := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo, AColFrom,
        LTo);
      if LColFrom < 0 then
        LColFrom := 0;
      if LColTo > LMax then
        LColTo := LMax;
      if LColTo > LColFrom then
      begin
        if Result >= System.Length(ARuns) then
          Exit;                            { 调用方缓冲不足：停止，不越界 }
        ARuns[Result].ColFrom := LColFrom;
        ARuns[Result].ColTo := LColTo;
        if LI = ACurrent then
          ACurrentInRow := Result;
        Inc(Result);
      end;
    end;
    Inc(LI);
  end;
end;

procedure BuildDiagRuns(AP: PAnsiChar; ALen, AStartByte, AByteFrom, AByteTo,
  AColFrom, AColOff, ABodyW: Integer;
  const ASpans: array of TEditorDiagnosticSpan;
  var ARuns: array of TTuiDiagRun; out ACount: Integer);
var
  LI, LFrom, LTo, LColFrom, LColTo: Integer;
  LSeverity: Byte;
  LSpan: TEditorDiagnosticSpan;
begin
  ACount := 0;
  if (System.Length(ASpans) <= 0) or (ALen <= 0) then
    Exit;
  if (AByteTo <= AByteFrom) or (ABodyW <= 0) then
    Exit;
  for LI := 0 to System.Length(ASpans) - 1 do
  begin
    LSpan := ASpans[LI];
    LFrom := Integer(LSpan.StartByte - AStartByte);
    LTo := Integer(LSpan.EndByte - AStartByte);
    if LFrom < 0 then
      LFrom := 0;
    if LTo > ALen then
      LTo := ALen;
    if LTo <= LFrom then
      Continue;
    { 与行服务同域：从视觉段起算的绝对显示列（续行不重扫行首）。 }
    LColFrom := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo,
      AColFrom, LFrom);
    LColTo := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo,
      AColFrom, LTo);
    if (LColTo <= LColFrom) or (LColFrom >= AColOff + ABodyW) or
      (LColTo <= AColOff) then
      Continue;
    LSeverity := Byte(Ord(LSpan.Severity));
    if (ACount > 0) and (ACount <= System.Length(ARuns)) and
      (ARuns[ACount - 1].Severity = LSeverity) and
      (LColFrom <= ARuns[ACount - 1].ColTo) then
    begin
      if LColTo > ARuns[ACount - 1].ColTo then
        ARuns[ACount - 1].ColTo := LColTo;
    end
    else
    begin
      if ACount >= System.Length(ARuns) then
        Exit;                            { 调用方缓冲不足：停止，不越界 }
      ARuns[ACount].ColFrom := LColFrom;
      ARuns[ACount].ColTo := LColTo;
      ARuns[ACount].Severity := LSeverity;
      Inc(ACount);
    end;
  end;
end;

function BuildMatchRuns(ALine, ALen, AByteFrom, AByteTo, AColFrom, AColOff,
  ABodyW: Integer; AP: PAnsiChar; const ASnap: TEditorMatchSnapshot;
  var ARuns: array of TTuiSelRun): Integer;
var
  LOfs, LCol, LMax, LCount: Integer;

  procedure AddAt(AOfs: Integer);
  begin
    if (AOfs < AByteFrom) or (AOfs >= AByteTo) or (AOfs < 0) or (AOfs >= ALen) then
      Exit;
    { T2.7：括号端列同样从视觉段起算。 }
    LCol := RowDisplayColInSpanP(AP, ALen, AByteFrom, AByteTo, AColFrom, AOfs);
    if (LCol + 1 <= AColOff) or (LCol >= LMax) then
      Exit;
    if LCount >= System.Length(ARuns) then
      Exit;
    ARuns[LCount].ColFrom := LCol;
    ARuns[LCount].ColTo := LCol + 1;
    Inc(LCount);
  end;

begin
  LCount := 0;
  LMax := AColOff + ABodyW;
  if ASnap.Has then
  begin
    if ALine = ASnap.OpenRow then
      AddAt(ASnap.OpenOfs);
    if not ((ASnap.CloseRow = ASnap.OpenRow) and
      (ASnap.CloseOfs = ASnap.OpenOfs)) and (ALine = ASnap.CloseRow) then
      AddAt(ASnap.CloseOfs);
  end;
  Result := LCount;
end;

end.
