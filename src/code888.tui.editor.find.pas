unit code888.tui.editor.find;

{ E-EDITOR3 E3-T2 — 查找/替换纯判据（单源匹配器）。

  裁决（2026-10-21，见 docs/remediation.md E3-T2「匹配器单源裁决」）：
  - **匹配在 app 侧单源**：本单元是唯一匹配实现（literal 子串、ASCII 折叠、
    整词边界复用 `tui.lex.TuiLexIsIdentChar`）。core 侧只有命中**渲染 setter**
    `SetFindHits`，无匹配算法；且该 setter 只在 `IInputEditor.Render` 内生效，
    编辑页走行渲染服务、不经 core Render（core 侧无 `SetFindHits` 消费者可达），
    故不消费——理由与证据记入 CONTRACT §E1.6。
  - **大小写口径 = smart-case**：查询含 ASCII 大写即区分大小写，否则 ASCII 折叠
    （非 ASCII 字节逐字节比较，不做 Unicode 大小写折叠——UTF-8 折叠需 core 面，
    本卡不做）。
  - **命中不重叠**：左到右扫描，命中后跳过该命中长度（与 core `SetFindHits`
    区间语义一致：区间半开 [Start, Start+Len)）。
  - **上限**：命中集按 `CODE888_TUI_FIND_MAX_HITS` 截断（防无选择性查询爆内存 /
    帧预算；界面显示真实前 N 条并标注截断）。

  纯函数、零 I/O、零全局状态：单测直接驱动，编辑页与探针共用同一实现。 }

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.text.width,
  nextpas.core.text.conv,
  code888.tui.editor.doc,
  code888.tui.lex;

type
  TEditorFindFlag = (effCaseSensitive, effWholeWord);
  TEditorFindFlags = set of TEditorFindFlag;

  { 命中区间：UTF-8 字节偏移（0-based 半开 [Start, Start+Len)）。 }
  TEditorFindHit = record
    Start, Len: Integer;
  end;
  TEditorFindHits = array of TEditorFindHit;
  PEditorFindHit = ^TEditorFindHit;

const
  { 命中集上限（版本单源）：超出即截断，界面按真实计数显示前 N 条。 }
  CODE888_TUI_FIND_MAX_HITS = 10000;

{ smart-case 口径：查询含 ASCII 大写 → effCaseSensitive；AWholeWord → 整词。 }
function EditorFindFlagsOf(const AQuery: string; AWholeWord: Boolean): TEditorFindFlags;

{ 全量匹配（单源）。空查询 → 空命中集。 }
function EditorFindAll(const AText, AQuery: string;
  AFlags: TEditorFindFlags): TEditorFindHits;

{ 全量匹配 + 截断位：ATruncated=True 表示命中超过
  CODE888_TUI_FIND_MAX_HITS 被截断（恰好等于上限时仍为 False）。 }
function EditorFindAllEx(const AText, AQuery: string;
  AFlags: TEditorFindFlags; out ATruncated: Boolean): TEditorFindHits;


{ T2.6：编辑跨度 → 命中集增量。AWindowText = 新文在
  [AWindowStart, AWindowStart+Length) 的切片（调用方按查询长向编辑点两侧
  扩边）；函数只在该窗口重匹配，保留编辑点前未受影响命中、把编辑点后的
  命中平移 Delta，并按左到右不重叠规则合并。返回 False = 需要调用方回退
  全量 FindRefresh（旧命中已截断/窗口截断/结果超上限）。 }
function EditorFindApplySpan(const AOldHits: TEditorFindHits;
  const AWindowText, AQuery: string; AFlags: TEditorFindFlags;
  AWindowStart, ANewLen, AEditStart, ARemoved, AInserted: Integer;
  out ANewHits: TEditorFindHits; out ATruncated: Boolean): Boolean;
{ 全部替换：一次成文（单次分配 + 单遍填充），ACount 返回替换处数。
  与 EditorFindAll 同口径（禁第二套匹配）。 }
function EditorReplaceAll(const AText, AQuery, AWithText: string;
  AFlags: TEditorFindFlags; out ACount: Integer): string;

{ 已知命中集 → 一次成文（单遍填充，不重跑匹配器）：调用方持有 AText 当前
  快照的命中集时用此入口（查找态不变量），与 EditorReplaceAll 同口径。 }
function EditorReplaceHits(const AText, AWithText: string;
  const AHits: TEditorFindHits): string;

{ 首个「可能与 [AOffset, +∞) 相交」的命中下标：命中按 Start 升序且不重叠，
  返回首个 Start+Len > AOffset 的下标；无则 Length(AHits)。二分 O(log n)。
  指针版供渲染面逐行取（页面持 `PEditorFindHit`，不复制命中集）。 }
function EditorFindFirstIntersect(const AHits: TEditorFindHits;
  AOffset: Integer): Integer;
function EditorFindFirstIntersectP(AP: PEditorFindHit; ACount,
  AOffset: Integer): Integer;

{ 首页点击/跳转：1-based 十进制行号解析（前后空白容忍；空/非法/0 → False）。 }
function EditorJumpLineOf(const AText: string; out ALine: Integer): Boolean;

{ 页脚栏文输入（单源格式面）：查找/替换两字段 + 命中计数 + 整词标；
  Field 0 = 查询、1 = 替换文（`▸` 标当前字段）；Width > 0 时按显示宽裁剪，
  截查询/替换段并保留右侧计数（`…` 收尾）。 }
type
  TEditorFindBarState = record
    Query, Replace: string;
    Hits, Cur: Integer;       { Cur = -1：无当前命中 }
    Field: Integer;
    ReplaceMode: Boolean;
    WholeWord: Boolean;
    Truncated: Boolean;       { 命中集达上限（计数显示 `N+`） }
    Width: Integer;           { 0 = 不裁剪；>0 = 目标显示宽 }
  end;

function EditorFindBarText(const S: TEditorFindBarState): string;

implementation

const
  kAsciiUpperA = Ord('A');
  kAsciiUpperZ = Ord('Z');
  kAsciiLowerA = Ord('a');
  kAsciiFold = 32;

function AsciiLower(C: Byte): Byte; inline;
begin
  if (C >= kAsciiUpperA) and (C <= kAsciiUpperZ) then
    Result := C + kAsciiFold
  else
    Result := C;
end;

{ 单字节等值：ACaseFold 时 ASCII 折叠，否则逐字节。 }
function ByteEq(ACaseFold: Boolean; A, B: Byte): Boolean; inline;
begin
  if ACaseFold then
    Result := AsciiLower(A) = AsciiLower(B)
  else
    Result := A = B;
end;

function HasAsciiUpper(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to System.Length(S) do
    if (Byte(S[I]) >= kAsciiUpperA) and (Byte(S[I]) <= kAsciiUpperZ) then
      Exit(True);
  Result := False;
end;

function EditorFindFlagsOf(const AQuery: string; AWholeWord: Boolean): TEditorFindFlags;
begin
  Result := [];
  if HasAsciiUpper(AQuery) then
    Include(Result, effCaseSensitive);
  if AWholeWord then
    Include(Result, effWholeWord);
end;

function MatchAt(const AP: PAnsiChar; AIndex: Integer; const AQuery: string;
  ACaseFold: Boolean): Boolean;
var
  I: Integer;
begin
  for I := 1 to System.Length(AQuery) do
    if not ByteEq(ACaseFold, Byte(AP[AIndex + I - 1]), Byte(AQuery[I])) then
      Exit(False);
  Result := True;
end;

function WordBounded(const AP: PAnsiChar; ATextLen, AStart, ALen: Integer): Boolean;
begin
  if (AStart > 0) and TuiLexIsIdentChar(AnsiChar(AP[AStart - 1])) then
    Exit(False);
  if (AStart + ALen < ATextLen) and
    TuiLexIsIdentChar(AnsiChar(AP[AStart + ALen])) then
    Exit(False);
  Result := True;
end;

const
  kFoldQueryCap = 256;      { 栈上折叠查询上限；更长走通用回退（罕见） }

{ 通用回退：超长查询（> kFoldQueryCap）逐字节比较（不折叠栈表）。 }
function FindAllGeneric(const AText, AQuery: string; ACaseFold,
  AWholeWord: Boolean; out ATruncated: Boolean): TEditorFindHits;
var
  LTextLen, LQueryLen, LStart, LN, LCap: Integer;
  LP: PAnsiChar;
begin
  ATruncated := False;
  System.SetLength(Result, 0);
  LQueryLen := System.Length(AQuery);
  LTextLen := System.Length(AText);
  if (LQueryLen = 0) or (LTextLen < LQueryLen) then
    Exit;
  LP := PAnsiChar(AText);
  LCap := 0;
  LN := 0;
  LStart := 0;
  while LStart + LQueryLen <= LTextLen do
  begin
    if MatchAt(LP, LStart, AQuery, ACaseFold) and
      ((not AWholeWord) or WordBounded(LP, LTextLen, LStart, LQueryLen)) then
    begin
      if LN >= CODE888_TUI_FIND_MAX_HITS then
      begin
        ATruncated := True;
        Break;
      end;
      if LN >= LCap then
      begin
        if LCap = 0 then
          LCap := 64
        else
          LCap := LCap * 2;
        if LCap > CODE888_TUI_FIND_MAX_HITS then
          LCap := CODE888_TUI_FIND_MAX_HITS;
        System.SetLength(Result, LCap);
      end;
      Result[LN].Start := LStart;
      Result[LN].Len := LQueryLen;
      Inc(LN);
      Inc(LStart, LQueryLen);         { 不重叠：跳过整命中 }
    end
    else
      Inc(LStart);
  end;
  System.SetLength(Result, LN);
end;


function EditorFindApplySpan(const AOldHits: TEditorFindHits;
  const AWindowText, AQuery: string; AFlags: TEditorFindFlags;
  AWindowStart, ANewLen, AEditStart, ARemoved, AInserted: Integer;
  out ANewHits: TEditorFindHits; out ATruncated: Boolean): Boolean;
var
  LWinHits: TEditorFindHits;
  LWinTrunc: Boolean;
  LDelta, LEditEnd, LQueryLen, LRescanStart, LRescanEnd: Integer;
  LBeforeN, LAfterI, LOldN, LWinN, LI, LN, LCap, LLastEnd: Integer;
  IB, IA, IW, LStartAbs, LCandStart, LCandLen, LBest, LBestSrc: Integer;
begin
  Result := False;
  ANewHits := nil;
  ATruncated := False;
  LQueryLen := System.Length(AQuery);
  if LQueryLen = 0 then
    Exit;
  LDelta := AInserted - ARemoved;
  LEditEnd := AEditStart + AInserted;
  LWinHits := EditorFindAllEx(AWindowText, AQuery, AFlags, LWinTrunc);
  if LWinTrunc then
    Exit;

  LOldN := System.Length(AOldHits);
  LWinN := System.Length(LWinHits);
  LRescanStart := AEditStart - LQueryLen;
  if LRescanStart < 0 then
    LRescanStart := 0;
  LRescanEnd := LEditEnd + LQueryLen;
  if LRescanEnd > ANewLen then
    LRescanEnd := ANewLen;
  LBeforeN := 0;
  while (LBeforeN < LOldN) and
    (AOldHits[LBeforeN].Start + AOldHits[LBeforeN].Len <= LRescanStart) do
    Inc(LBeforeN);
  LAfterI := LBeforeN;
  while (LAfterI < LOldN) and
    ((AOldHits[LAfterI].Start < LRescanEnd) or
     (AOldHits[LAfterI].Start < AEditStart + ARemoved)) do
    Inc(LAfterI);

  LCap := LBeforeN + (LOldN - LAfterI) + LWinN;
  if LCap > CODE888_TUI_FIND_MAX_HITS then
    Exit;
  if LCap = 0 then
  begin
    Result := True;
    Exit;
  end;
  System.SetLength(ANewHits, LCap);

  IB := 0;
  IA := LAfterI;
  IW := 0;
  LN := 0;
  LLastEnd := 0;
  while (IB < LBeforeN) or (IA < LOldN) or (IW < LWinN) do
  begin
    { 窗口命中：只保留与编辑区间相交者（其余已在旧命中里）。 }
    while IW < LWinN do
    begin
      LStartAbs := AWindowStart + LWinHits[IW].Start;
      if (LStartAbs + LWinHits[IW].Len > LRescanStart) and
        (LStartAbs < LRescanEnd) then
        Break;
      Inc(IW);
    end;
    LBest := High(Integer);
    LBestSrc := 0;
    if IB < LBeforeN then
    begin
      LBest := AOldHits[IB].Start;
      LBestSrc := 1;
    end;
    if IA < LOldN then
    begin
      LCandStart := AOldHits[IA].Start + LDelta;
      if LCandStart < LBest then
      begin
        LBest := LCandStart;
        LBestSrc := 2;
      end;
    end;
    if IW < LWinN then
    begin
      LCandStart := AWindowStart + LWinHits[IW].Start;
      if LCandStart < LBest then
      begin
        LBest := LCandStart;
        LBestSrc := 3;
      end;
    end;
    if LBestSrc = 1 then
    begin
      LCandStart := AOldHits[IB].Start;
      LCandLen := AOldHits[IB].Len;
      Inc(IB);
    end
    else if LBestSrc = 2 then
    begin
      LCandStart := AOldHits[IA].Start + LDelta;
      LCandLen := AOldHits[IA].Len;
      Inc(IA);
    end
    else
    begin
      LCandStart := AWindowStart + LWinHits[IW].Start;
      LCandLen := LWinHits[IW].Len;
      Inc(IW);
    end;
    if LCandStart < LLastEnd then
      Continue;                        { 合并后仍保持左到右不重叠 }
    ANewHits[LN].Start := LCandStart;
    ANewHits[LN].Len := LCandLen;
    Inc(LN);
    LLastEnd := LCandStart + LCandLen;
  end;
  System.SetLength(ANewHits, LN);
  Result := True;
end;

{ 单源匹配（热路径）：查询折叠进栈表 + 首字节快筛 + 命中后整段跳过。
  O(n) 单遍、无逐位置函数调用；命中集按倍增扩容（上限即停）。 }
function EditorFindAll(const AText, AQuery: string;
  AFlags: TEditorFindFlags): TEditorFindHits;
var
  LTruncated: Boolean;
begin
  Result := EditorFindAllEx(AText, AQuery, AFlags, LTruncated);
end;

function EditorFindAllEx(const AText, AQuery: string;
  AFlags: TEditorFindFlags; out ATruncated: Boolean): TEditorFindHits;
var
  LCaseFold, LWholeWord: Boolean;
  LTextLen, LQueryLen, LPos, LLimit, LN, LCap, LJ, LI: Integer;
  LP: PAnsiChar;
  LQ: array[0..kFoldQueryCap - 1] of Byte;
  LMap: array[0..255] of Byte;
begin
  ATruncated := False;
  System.SetLength(Result, 0);
  LQueryLen := System.Length(AQuery);
  LTextLen := System.Length(AText);
  if (LQueryLen = 0) or (LTextLen < LQueryLen) then
    Exit;
  LCaseFold := not (effCaseSensitive in AFlags);
  LWholeWord := effWholeWord in AFlags;
  if LQueryLen > kFoldQueryCap then
    Exit(FindAllGeneric(AText, AQuery, LCaseFold, LWholeWord, ATruncated));
  if LCaseFold then
    for LI := 0 to 255 do
      if (LI >= kAsciiUpperA) and (LI <= kAsciiUpperZ) then
        LMap[LI] := Byte(LI + kAsciiFold)
      else
        LMap[LI] := Byte(LI);
  for LJ := 0 to LQueryLen - 1 do
    if LCaseFold then
      LQ[LJ] := LMap[Byte(AQuery[LJ + 1])]
    else
      LQ[LJ] := Byte(AQuery[LJ + 1]);
  LP := PAnsiChar(AText);
  LLimit := LTextLen - LQueryLen;      { 末个可起始位置（含） }
  LCap := 0;
  LN := 0;
  LPos := 0;
  { 两条专用内环：折叠/精确各一条——循环不变量不进逐字节分支（热路径）。 }
  if LCaseFold then
  begin
    while LPos <= LLimit do
    begin
      if LMap[Byte(LP[LPos])] <> LQ[0] then
      begin
        Inc(LPos);
        Continue;
      end;
      LJ := 1;
      while (LJ < LQueryLen) and (LMap[Byte(LP[LPos + LJ])] = LQ[LJ]) do
        Inc(LJ);
      if (LJ = LQueryLen) and
        ((not LWholeWord) or WordBounded(LP, LTextLen, LPos, LQueryLen)) then
      begin
        if LN >= CODE888_TUI_FIND_MAX_HITS then
        begin
          ATruncated := True;
          Break;
        end;
        if LN >= LCap then
        begin
          if LCap = 0 then
            LCap := 64
          else
            LCap := LCap * 2;
          if LCap > CODE888_TUI_FIND_MAX_HITS then
            LCap := CODE888_TUI_FIND_MAX_HITS;
          System.SetLength(Result, LCap);
        end;
        Result[LN].Start := LPos;
        Result[LN].Len := LQueryLen;
        Inc(LN);
        Inc(LPos, LQueryLen);          { 不重叠：跳过整命中 }
      end
      else
        Inc(LPos);
    end;
  end
  else
  begin
    while LPos <= LLimit do
    begin
      if Byte(LP[LPos]) <> LQ[0] then
      begin
        Inc(LPos);
        Continue;
      end;
      LJ := 1;
      while (LJ < LQueryLen) and (Byte(LP[LPos + LJ]) = LQ[LJ]) do
        Inc(LJ);
      if (LJ = LQueryLen) and
        ((not LWholeWord) or WordBounded(LP, LTextLen, LPos, LQueryLen)) then
      begin
        if LN >= CODE888_TUI_FIND_MAX_HITS then
        begin
          ATruncated := True;
          Break;
        end;
        if LN >= LCap then
        begin
          if LCap = 0 then
            LCap := 64
          else
            LCap := LCap * 2;
          if LCap > CODE888_TUI_FIND_MAX_HITS then
            LCap := CODE888_TUI_FIND_MAX_HITS;
          System.SetLength(Result, LCap);
        end;
        Result[LN].Start := LPos;
        Result[LN].Len := LQueryLen;
        Inc(LN);
        Inc(LPos, LQueryLen);          { 不重叠：跳过整命中 }
      end
      else
        Inc(LPos);
    end;
  end;
  System.SetLength(Result, LN);
end;

{ 已知命中集 → 一次成文（单遍填充，不重跑匹配器）：调用方保证 AHits 是
  AText 快照的命中（`editor` 查找态的不变量）。与 EditorReplaceAll 同口径。 }
function EditorReplaceHits(const AText, AWithText: string;
  const AHits: TEditorFindHits): string;
var
  I, LPos, LNewLen, LOut: Integer;
begin
  if System.Length(AHits) = 0 then
    Exit(AText);
  LNewLen := System.Length(AText);
  for I := 0 to System.Length(AHits) - 1 do
    Inc(LNewLen, System.Length(AWithText) - AHits[I].Len);
  System.SetLength(Result, LNewLen);
  LPos := 0;
  LOut := 1;
  for I := 0 to System.Length(AHits) - 1 do
  begin
    if AHits[I].Start > LPos then
    begin
      System.Move(AText[LPos + 1], Result[LOut], AHits[I].Start - LPos);
      Inc(LOut, AHits[I].Start - LPos);
    end;
    if System.Length(AWithText) > 0 then
    begin
      System.Move(AWithText[1], Result[LOut], System.Length(AWithText));
      Inc(LOut, System.Length(AWithText));
    end;
    LPos := AHits[I].Start + AHits[I].Len;
  end;
  if LPos < System.Length(AText) then
    System.Move(AText[LPos + 1], Result[LOut], System.Length(AText) - LPos);
end;

function EditorReplaceAll(const AText, AQuery, AWithText: string;
  AFlags: TEditorFindFlags; out ACount: Integer): string;
var
  LHits: TEditorFindHits;
begin
  LHits := EditorFindAll(AText, AQuery, AFlags);
  ACount := System.Length(LHits);
  Result := EditorReplaceHits(AText, AWithText, LHits);
end;

function EditorFindFirstIntersectP(AP: PEditorFindHit; ACount,
  AOffset: Integer): Integer;
var
  LLo, LHi, LMid: Integer;
  LHit: PEditorFindHit;
begin
  LLo := 0;
  LHi := ACount;
  while LLo < LHi do
  begin
    LMid := (LLo + LHi) div 2;
    LHit := AP + LMid;
    if LHit^.Start + LHit^.Len > AOffset then
      LHi := LMid
    else
      LLo := LMid + 1;
  end;
  Result := LLo;
end;

function EditorFindFirstIntersect(const AHits: TEditorFindHits;
  AOffset: Integer): Integer;
begin
  if System.Length(AHits) = 0 then
    Exit(0);
  Result := EditorFindFirstIntersectP(@AHits[0], System.Length(AHits), AOffset);
end;

function EditorJumpLineOf(const AText: string; out ALine: Integer): Boolean;
var
  I, LFrom, LTo, LDigits: Integer;
  LAcc: Int64;
begin
  ALine := 0;
  LFrom := 1;
  LTo := System.Length(AText);
  while (LFrom <= LTo) and (AText[LFrom] = ' ') do
    Inc(LFrom);
  while (LTo >= LFrom) and (AText[LTo] = ' ') do
    Dec(LTo);
  if LFrom > LTo then
    Exit(False);
  LAcc := 0;
  LDigits := 0;
  for I := LFrom to LTo do
  begin
    if (AText[I] < '0') or (AText[I] > '9') then
      Exit(False);
    LAcc := LAcc * 10 + (Ord(AText[I]) - Ord('0'));
    Inc(LDigits);
    if (LDigits > 7) or (LAcc > High(Integer)) then
      Exit(False);
  end;
  if LAcc < 1 then
    Exit(False);
  ALine := Integer(LAcc);
  Result := True;
end;

{ 十进制（core 门面 IntToStr：本单元零 RTL；栏文非热路径，可分配）。 }
function BarIntStr(AValue: Integer): string;
begin
  Result := IntToStr(AValue);
end;

function EditorFindBarText(const S: TEditorFindBarState): string;
var
  LHead, LMid, LTail: string;
  LAvail: Integer;
begin
  if S.ReplaceMode then
  begin
    if S.Field = 1 then
    begin
      LHead := S.Query + '→▸';
      LMid := S.Replace;
    end
    else
    begin
      LHead := '▸';
      LMid := S.Query + '→' + S.Replace;
    end;
  end
  else
  begin
    LHead := '▸';
    LMid := S.Query;
  end;
  LTail := '';
  if S.Query <> '' then
  begin
    if S.Truncated then
    begin
      { 截断标只跟总数（当前下标仍是真实前 N 条内） }
      if S.Hits > 0 then
        LTail := BarIntStr(S.Hits) + '+'
      else
        LTail := '0';
    end
    else if S.Hits > 0 then
      LTail := BarIntStr(S.Hits)
    else
      LTail := '0';
    if S.Cur >= 0 then
      LTail := BarIntStr(S.Cur + 1) + '/' + LTail
    else
      LTail := '0/' + LTail;
    if S.WholeWord then
      LTail := 'W ' + LTail;
    LTail := '  ' + LTail;
  end;
  Result := LHead + LMid + LTail;
  if (S.Width > 0) and (Integer(StringDisplayWidth(Result)) > S.Width) then
  begin
    LAvail := S.Width - Integer(StringDisplayWidth(LHead)) -
      Integer(StringDisplayWidth(LTail)) - 1;
    if LAvail < 0 then
      LAvail := 0;
    Result := LHead + TruncateToWidth(LMid, LAvail) + '…' + LTail;
  end;
end;

end.
