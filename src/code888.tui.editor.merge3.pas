unit code888.tui.editor.merge3;

{**
 * T7.4 — 行级三方合并（base / local / remote；纯函数、零 IO）。
 *
 * 复用 core `nextpas.core.diff` 的 Myers 行差异：base→local、base→remote
 * 各得一组「替换区间」；按 base 行号扫描两组改动：
 *   · 单侧改动且与另一侧不重叠 → 直接采用；
 *   · 两侧改动区间重叠且替换文本相同 → 只保留一份；
 *   · 重叠且不同 → 写标准冲突块
 *       <<<<<<< local
 *       ...
 *       =======
 *       ...
 *       >>>>>>> disk
 *     并计 Conflicts。
 * 行尾/EOL 取 local 文本（编辑器内存模型恒 LF；调用方负责把磁盘形状归一）。
 *
 * 不造第二套 diff：区间来自 core Myers；不碰磁盘/线程/UI。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  TEditorMerge3Result = record
    MergedText: string;
    Conflicts: Integer;
    Ok: Boolean;
    Reason: string;
  end;

{ 合并 base/local/remote；Result=True 表示计算完成（即使有冲突标记）。
  冲突数 >0 时 MergedText 含标记，调用方应让用户审阅/手工解决。 }
function EditorMerge3(const ABaseText, ALocalText, ARemoteText: string;
  out AResult: TEditorMerge3Result): Boolean;

implementation

uses
  nextpas.core.text.conv,
  code888.tools.patch,
  nextpas.core.diff,
  nextpas.core.diff.base;

type
  TEditChange = record
    BaseStart: Integer;    { 0-based base 行下标 }
    BaseCount: Integer;    { 删除的 base 行数；0 = 纯插入 }
    Lines: TStringArray;   { 替换/插入的行 }
  end;
  TEditChangeArray = array of TEditChange;

function BuildChanges(const AOld, ANew: TStringArray): TEditChangeArray;
var
  LEdits: TDiffEditArray;
  LI, LStart, LOldPos: Integer;
  LCur: TEditChange;
  LHave: Boolean;
begin
  Result := nil;
  LEdits := DiffLines(AOld, ANew);
  LOldPos := 0;
  LHave := False;
  LCur.BaseStart := 0;
  LCur.BaseCount := 0;
  LCur.Lines := nil;
  for LI := 0 to System.High(LEdits) do
  begin
    case LEdits[LI].Action of
      daEqual:
        begin
          if LHave then
          begin
            System.SetLength(Result, System.Length(Result) + 1);
            Result[System.High(Result)] := LCur;
            LHave := False;
            LCur.BaseCount := 0;
            LCur.Lines := nil;
          end;
          LOldPos := LEdits[LI].OldIndex + 1;
        end;
      daDelete:
        begin
          if not LHave then
          begin
            LHave := True;
            LCur.BaseStart := LOldPos;
          end;
          Inc(LCur.BaseCount);
          Inc(LOldPos);
        end;
      daInsert:
        begin
          if not LHave then
          begin
            LHave := True;
            LCur.BaseStart := LOldPos;
          end;
          System.SetLength(LCur.Lines, System.Length(LCur.Lines) + 1);
          LCur.Lines[System.High(LCur.Lines)] :=
            ANew[LEdits[LI].NewIndex];
        end;
    end;
  end;
  if LHave then
  begin
    System.SetLength(Result, System.Length(Result) + 1);
    Result[System.High(Result)] := LCur;
  end;
end;

function ChangeEnd(const C: TEditChange): Integer; inline;
begin
  Result := C.BaseStart + C.BaseCount;
end;

function Overlaps(const A, B: TEditChange): Boolean;
var
  LAEnd, LBEnd: Integer;
begin
  LAEnd := A.BaseStart + A.BaseCount;
  LBEnd := B.BaseStart + B.BaseCount;
  if (A.BaseCount = 0) and (B.BaseCount = 0) then
    Exit(A.BaseStart = B.BaseStart);
  if A.BaseCount = 0 then
    Exit((A.BaseStart > B.BaseStart) and (A.BaseStart < LBEnd));
  if B.BaseCount = 0 then
    Exit((B.BaseStart > A.BaseStart) and (B.BaseStart < LAEnd));
  Result := (A.BaseStart < LBEnd) and (B.BaseStart < LAEnd);
end;

procedure AppendLine(var ALines: TStringArray; const AText: string);
var
  LN: Integer;
begin
  LN := System.Length(ALines);
  System.SetLength(ALines, LN + 1);
  ALines[LN] := AText;
end;

procedure AppendLines(var ALines: TStringArray; const ASrc: TStringArray);
var
  LI: Integer;
begin
  for LI := 0 to System.High(ASrc) do
    AppendLine(ALines, ASrc[LI]);
end;

{ 在 base[AStart..AEnd) 上应用本侧改动（改动必须落在该区间内）。 }
function ApplyChanges(const ABase: TStringArray;
  const AChanges: TEditChangeArray; AChangeStart, AChangeEnd: Integer;
  AStart, AEnd: Integer): TStringArray;
var
  LI, LPos: Integer;
begin
  Result := nil;
  LPos := AStart;
  for LI := AChangeStart to AChangeEnd - 1 do
  begin
    while LPos < AChanges[LI].BaseStart do
    begin
      AppendLine(Result, ABase[LPos]);
      Inc(LPos);
    end;
    AppendLines(Result, AChanges[LI].Lines);
    LPos := AChanges[LI].BaseStart + AChanges[LI].BaseCount;
  end;
  while LPos < AEnd do
  begin
    AppendLine(Result, ABase[LPos]);
    Inc(LPos);
  end;
end;

function SameLines(const A, B: TStringArray): Boolean;
var
  LI: Integer;
begin
  if System.Length(A) <> System.Length(B) then
    Exit(False);
  for LI := 0 to System.High(A) do
    if A[LI] <> B[LI] then
      Exit(False);
  Result := True;
end;

function EditorMerge3(const ABaseText, ALocalText, ARemoteText: string;
  out AResult: TEditorMerge3Result): Boolean;
var
  LBase, LLocal, LRemote, LMerged: TStringArray;
  LBaseNL, LLocalNL, LRemoteNL, LMergedNL: Boolean;
  LEOL: string;
  LLocalCh, LRemoteCh: TEditChangeArray;
  LI, LJ, LPos, LClusterStart, LClusterEnd, LLocalStart, LRemoteStart: Integer;
  LLocalPart, LRemotePart: TStringArray;
  LNeedExtend: Boolean;
begin
  AResult.MergedText := '';
  AResult.Conflicts := 0;
  AResult.Ok := False;
  AResult.Reason := '';
  Result := False;
  SplitPatchText(ABaseText, LBase, LBaseNL, LEOL);
  SplitPatchText(ARemoteText, LRemote, LRemoteNL);
  SplitPatchText(ALocalText, LLocal, LLocalNL, LEOL);
  LLocalCh := BuildChanges(LBase, LLocal);
  LRemoteCh := BuildChanges(LBase, LRemote);
  LMerged := nil;
  LPos := 0;
  LI := 0;
  LJ := 0;
  while (LPos < System.Length(LBase)) or (LI < System.Length(LLocalCh)) or
    (LJ < System.Length(LRemoteCh)) do
  begin
    if (LI < System.Length(LLocalCh)) and
      (LLocalCh[LI].BaseStart < LPos) then
      Inc(LI);
    if (LJ < System.Length(LRemoteCh)) and
      (LRemoteCh[LJ].BaseStart < LPos) then
      Inc(LJ);
    if (LI >= System.Length(LLocalCh)) and (LJ >= System.Length(LRemoteCh)) then
    begin
      while LPos < System.Length(LBase) do
      begin
        AppendLine(LMerged, LBase[LPos]);
        Inc(LPos);
      end;
      Break;
    end;
    if (LJ >= System.Length(LRemoteCh)) or
      ((LI < System.Length(LLocalCh)) and
       (LLocalCh[LI].BaseStart <= LRemoteCh[LJ].BaseStart)) then
    begin
      { 本地侧先/单侧：若无 remote 与之重叠则直接采用。 }
      if (LJ >= System.Length(LRemoteCh)) or
        (not Overlaps(LLocalCh[LI], LRemoteCh[LJ])) then
      begin
        while LPos < LLocalCh[LI].BaseStart do
        begin
          AppendLine(LMerged, LBase[LPos]);
          Inc(LPos);
        end;
        AppendLines(LMerged, LLocalCh[LI].Lines);
        LPos := LLocalCh[LI].BaseStart + LLocalCh[LI].BaseCount;
        Inc(LI);
        Continue;
      end;
    end
    else if (LI >= System.Length(LLocalCh)) or
      (not Overlaps(LLocalCh[LI], LRemoteCh[LJ])) then
    begin
      while LPos < LRemoteCh[LJ].BaseStart do
      begin
        AppendLine(LMerged, LBase[LPos]);
        Inc(LPos);
      end;
      AppendLines(LMerged, LRemoteCh[LJ].Lines);
      LPos := LRemoteCh[LJ].BaseStart + LRemoteCh[LJ].BaseCount;
      Inc(LJ);
      Continue;
    end;
    { 冲突簇：从最早改动起，吸收两侧所有重叠改动。 }
    if (LI < System.Length(LLocalCh)) and (LJ < System.Length(LRemoteCh)) then
    begin
      if LLocalCh[LI].BaseStart <= LRemoteCh[LJ].BaseStart then
      begin
        LClusterStart := LLocalCh[LI].BaseStart;
        LClusterEnd := ChangeEnd(LLocalCh[LI]);
      end
      else
      begin
        LClusterStart := LRemoteCh[LJ].BaseStart;
        LClusterEnd := ChangeEnd(LRemoteCh[LJ]);
      end;
    end
    else if LI < System.Length(LLocalCh) then
    begin
      LClusterStart := LLocalCh[LI].BaseStart;
      LClusterEnd := ChangeEnd(LLocalCh[LI]);
    end
    else
    begin
      LClusterStart := LRemoteCh[LJ].BaseStart;
      LClusterEnd := ChangeEnd(LRemoteCh[LJ]);
    end;
    repeat
      LNeedExtend := False;
      while (LI < System.Length(LLocalCh)) and
        ((LLocalCh[LI].BaseStart < LClusterEnd) or
         ((LLocalCh[LI].BaseCount = 0) and
          (LLocalCh[LI].BaseStart = LClusterStart))) do
      begin
        if ChangeEnd(LLocalCh[LI]) > LClusterEnd then
        begin
          LClusterEnd := ChangeEnd(LLocalCh[LI]);
          LNeedExtend := True;
        end;
        Inc(LI);
      end;
      while (LJ < System.Length(LRemoteCh)) and
        ((LRemoteCh[LJ].BaseStart < LClusterEnd) or
         ((LRemoteCh[LJ].BaseCount = 0) and
          (LRemoteCh[LJ].BaseStart = LClusterStart))) do
      begin
        if ChangeEnd(LRemoteCh[LJ]) > LClusterEnd then
        begin
          LClusterEnd := ChangeEnd(LRemoteCh[LJ]);
          LNeedExtend := True;
        end;
        Inc(LJ);
      end;
    until not LNeedExtend;
    if LClusterStart < LPos then
      LClusterStart := LPos;
    while LPos < LClusterStart do
    begin
      AppendLine(LMerged, LBase[LPos]);
      Inc(LPos);
    end;
    { 重新找出本簇内的两侧改动起点。 }
    LLocalStart := 0;
    while (LLocalStart < System.Length(LLocalCh)) and
      (LLocalCh[LLocalStart].BaseStart < LClusterStart) do
      Inc(LLocalStart);
    LRemoteStart := 0;
    while (LRemoteStart < System.Length(LRemoteCh)) and
      (LRemoteCh[LRemoteStart].BaseStart < LClusterStart) do
      Inc(LRemoteStart);
    { 上面扫描已把 LI/LJ 推过簇；为构造两侧文本，重扫本簇范围。 }
    LLocalStart := 0;
    while (LLocalStart < System.Length(LLocalCh)) and
      (LLocalCh[LLocalStart].BaseStart < LClusterStart) do
      Inc(LLocalStart);
    LRemoteStart := 0;
    while (LRemoteStart < System.Length(LRemoteCh)) and
      (LRemoteCh[LRemoteStart].BaseStart < LClusterStart) do
      Inc(LRemoteStart);
    LLocalPart := ApplyChanges(LBase, LLocalCh, LLocalStart, LI,
      LClusterStart, LClusterEnd);
    LRemotePart := ApplyChanges(LBase, LRemoteCh, LRemoteStart, LJ,
      LClusterStart, LClusterEnd);
    if SameLines(LLocalPart, LRemotePart) then
      AppendLines(LMerged, LLocalPart)
    else
    begin
      AppendLine(LMerged, '<<<<<<< local');
      AppendLines(LMerged, LLocalPart);
      AppendLine(LMerged, '=======');
      AppendLines(LMerged, LRemotePart);
      AppendLine(LMerged, '>>>>>>> disk');
      Inc(AResult.Conflicts);
    end;
    LPos := LClusterEnd;
  end;
  while LPos < System.Length(LBase) do
  begin
    AppendLine(LMerged, LBase[LPos]);
    Inc(LPos);
  end;
  LMergedNL := LLocalNL;
  AResult.MergedText := JoinPatchLines(LMerged, LMergedNL, LEOL);
  AResult.Ok := True;
  Result := True;
end;

end.
