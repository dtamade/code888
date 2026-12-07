unit code888.tui.editor.diff.semantic;

{**
 * T7.4 — 语义（词级）diff：给行级 Myers 结果补「行内哪些片段变了」。
 *
 * 输入一对旧/新正文行，输出两侧被改片段在行内的 1-based 字节区间；复用
 * core `nextpas.core.text.utf8` 的码点迭代与 `text.width` 的显示宽度，不造
 * 第二套 UTF-8/宽度算法。词法只有两类：ASCII 标识符/数字/下划线成词，
 * 空白成段，其余码点逐字；CJK 逐字比较，避免把整句当一个词。
 *
 * 纪律：
 *   · 两侧完全相等 → True + 空区间；
 *   · 纯空白差异 → True + 空区间（行级 diff 已标出，行内不再加噪）；
 *   · 任一侧 token 超过 kEditorSemanticMaxTokens → False + 空区间
 *     （fail-soft，渲染侧不加强调，绝不因超长行卡帧）；
 *   · 纯函数、零 IO；显示列换算 `EditorSemanticColumnOf` 同在纯层。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  { 行内 token 上限：LCS 是 O(n*m)，256² 在交互预算内；超帽不加强调。 }
  kEditorSemanticMaxTokens = 256;

type
  { 1-based 字节区间。StartByte 指向片段首字节，LenBytes 为字节长度。 }
  TEditorSemanticRange = record
    StartByte: Integer;
    LenBytes: Integer;
  end;
  TEditorSemanticRangeArray = array of TEditorSemanticRange;

{ 计算两行的词级改动区间。Result=False = 超帽/无法计算，出参为空。 }
function EditorSemanticWordRanges(const AOldLine, ANewLine: string;
  out AOldRanges, ANewRanges: TEditorSemanticRangeArray): Boolean;

{ 行内 1-based 字节偏移 → 0-based 显示列（CJK 宽 2）。越界钳制。 }
function EditorSemanticColumnOf(const ALine: string; AByteOffset: Integer): Integer;

implementation

uses
  nextpas.core.text.utf8,
  nextpas.core.text.width;

type
  TSemToken = record
    StartByte: Integer;
    LenBytes: Integer;
    Text: string;
    IsSpace: Boolean;
  end;
  TSemTokenArray = array of TSemToken;

function IsWordByte(B: Byte): Boolean; inline;
begin
  Result := ((B >= Ord('a')) and (B <= Ord('z'))) or
    ((B >= Ord('A')) and (B <= Ord('Z'))) or
    ((B >= Ord('0')) and (B <= Ord('9'))) or (B = Ord('_'));
end;

function SemanticTokenizeLine(const ALine: string; out ATokens: TSemTokenArray): Boolean;
var
  LIter: TUTF8Iterator;
  LCode: UInt32;
  LStart, LEnd: SizeUInt;
  LBytes: Byte;
  LIsWord, LIsSpace: Boolean;
  LSa: Byte;
begin
  ATokens := nil;
  Result := True;
  if ALine = '' then
    Exit;
  LIter.Init(PByte(@ALine[1]), System.Length(ALine));
  while LIter.HasNext do
  begin
    LStart := LIter.Position;
    if not LIter.Next(LCode) then
      Break;
    LEnd := LIter.Position;
    LBytes := LEnd - LStart;
    if LBytes = 1 then
    begin
      LSa := Byte(ALine[LStart + 1]);
      LIsWord := IsWordByte(LSa);
      LIsSpace := (LSa = Ord(' ')) or (LSa = Ord(#9));
    end
    else
    begin
      LIsWord := False;
      LIsSpace := False;
    end;
    SetLength(ATokens, System.Length(ATokens) + 1);
    with ATokens[System.High(ATokens)] do
    begin
      StartByte := Integer(LStart) + 1;
      LenBytes := Integer(LBytes);
      Text := System.Copy(ALine, StartByte, LenBytes);
      IsSpace := LIsSpace;
    end;
    { 词/空白连续段合并：只在 ASCII 同类字节间扩展。 }
    if (LBytes = 1) and (LIsWord or LIsSpace) then
    begin
      while LIter.HasNext do
      begin
        LSa := Byte(ALine[LIter.Position + 1]);
        if LIsWord then
        begin
          if not IsWordByte(LSa) then
            Break;
        end
        else if (LSa <> Ord(' ')) and (LSa <> Ord(#9)) then
          Break;
        LStart := LIter.Position;
        LIter.Next(LCode);
        with ATokens[System.High(ATokens)] do
        begin
          LenBytes := LenBytes + 1;
          Text := Text + AnsiChar(Byte(ALine[LStart + 1]));
        end;
      end;
    end;
    if System.Length(ATokens) > kEditorSemanticMaxTokens then
    begin
      ATokens := nil;
      Exit(False);
    end;
  end;
end;

procedure AppendRange(var ARanges: TEditorSemanticRangeArray;
  AStartByte, ALenBytes: Integer);
var
  LN: Integer;
begin
  if ALenBytes <= 0 then
    Exit;
  LN := System.Length(ARanges);
  if (LN > 0) and
    (ARanges[LN - 1].StartByte + ARanges[LN - 1].LenBytes = AStartByte) then
  begin
    ARanges[LN - 1].LenBytes := ARanges[LN - 1].LenBytes + ALenBytes;
    Exit;
  end;
  System.SetLength(ARanges, LN + 1);
  ARanges[LN].StartByte := AStartByte;
  ARanges[LN].LenBytes := ALenBytes;
end;

function EditorSemanticWordRanges(const AOldLine, ANewLine: string;
  out AOldRanges, ANewRanges: TEditorSemanticRangeArray): Boolean;
var
  LOld, LNew: TSemTokenArray;
  LDp: array of array of Integer;
  LI, LJ, LOldLen, LNewLen: Integer;
  LKeepOld, LKeepNew: array of Boolean;

  procedure MarkKeep(AOldIdx, ANewIdx: Integer); inline;
  begin
    LKeepOld[AOldIdx] := True;
    LKeepNew[ANewIdx] := True;
  end;

begin
  AOldRanges := nil;
  ANewRanges := nil;
  Result := False;
  if AOldLine = ANewLine then
    Exit(True);
  if not SemanticTokenizeLine(AOldLine, LOld) then
    Exit;
  if not SemanticTokenizeLine(ANewLine, LNew) then
    Exit;
  LOldLen := System.Length(LOld);
  LNewLen := System.Length(LNew);
  if (LOldLen = 0) or (LNewLen = 0) then
  begin
    if LOldLen > 0 then
      for LI := 0 to LOldLen - 1 do
        if not LOld[LI].IsSpace then
          AppendRange(AOldRanges, LOld[LI].StartByte, LOld[LI].LenBytes);
    if LNewLen > 0 then
      for LJ := 0 to LNewLen - 1 do
        if not LNew[LJ].IsSpace then
          AppendRange(ANewRanges, LNew[LJ].StartByte, LNew[LJ].LenBytes);
    Exit(True);
  end;
  System.SetLength(LDp, LOldLen + 1);
  for LI := 0 to LOldLen do
    System.SetLength(LDp[LI], LNewLen + 1);
  for LI := 1 to LOldLen do
    for LJ := 1 to LNewLen do
      if LOld[LI - 1].Text = LNew[LJ - 1].Text then
        LDp[LI][LJ] := LDp[LI - 1][LJ - 1] + 1
      else if LDp[LI - 1][LJ] >= LDp[LI][LJ - 1] then
        LDp[LI][LJ] := LDp[LI - 1][LJ]
      else
        LDp[LI][LJ] := LDp[LI][LJ - 1];
  System.SetLength(LKeepOld, LOldLen);
  System.SetLength(LKeepNew, LNewLen);
  LI := LOldLen;
  LJ := LNewLen;
  while (LI > 0) and (LJ > 0) do
    if LOld[LI - 1].Text = LNew[LJ - 1].Text then
    begin
      MarkKeep(LI - 1, LJ - 1);
      Dec(LI);
      Dec(LJ);
    end
    else if LDp[LI - 1][LJ] >= LDp[LI][LJ - 1] then
      Dec(LI)
    else
      Dec(LJ);
  for LI := 0 to LOldLen - 1 do
    if (not LKeepOld[LI]) and (not LOld[LI].IsSpace) then
      AppendRange(AOldRanges, LOld[LI].StartByte, LOld[LI].LenBytes);
  for LJ := 0 to LNewLen - 1 do
    if (not LKeepNew[LJ]) and (not LNew[LJ].IsSpace) then
      AppendRange(ANewRanges, LNew[LJ].StartByte, LNew[LJ].LenBytes);
  Result := True;
end;

function EditorSemanticColumnOf(const ALine: string;
  AByteOffset: Integer): Integer;
var
  LLen: Integer;
begin
  if AByteOffset <= 1 then
    Exit(0);
  LLen := AByteOffset - 1;
  if LLen > System.Length(ALine) then
    LLen := System.Length(ALine);
  if LLen <= 0 then
    Exit(0);
  Result := Integer(StringDisplayWidth(System.Copy(ALine, 1, LLen)));
end;

end.
