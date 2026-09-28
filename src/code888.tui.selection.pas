unit code888.tui.selection;

{**
 * M13 S13 — 文本选择状态机（纯函数，无 IO、无时钟）。
 *
 * 坐标 = 逻辑行（模型行，非 wrap 行）+ 显示列；「wrap 续行不换行」在
 * 逻辑行坐标下自然成立。模式三态（LAYOUT §7.2，汲取 grok text_selection）：
 *   smFlash / smHold / smWordSelect（默认）——约束高亮生命周期、双击、
 *   释放复制三个维度在编译期不漂移。
 *
 * 时间依赖（双击判定 <500ms）由调用方（session/AppLoop 时钟）注入——
 * 状态机本身不持时钟（LAYOUT §7.2 P1-6）。
 *
 * 复制粘合：调用方取 SelText 后走 core TClipboard（已存在，无需反哺）。
 * 列→字节偏移（BytePosForCol）为 core ColWidthUpTo 的二分逆映射，
 * 反哺候选（core 暂缺）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.tui.base;

type
  TTuiSelectionMode = (smFlash, smHold, smWordSelect);

  { 选区（Anchor/Head 无序；Normalize 后 Anchor = 左上） }
  TTextSelection = record
    Active: Boolean;
    Mode: TTuiSelectionMode;
    Anchor: TPosition;   { 按下起点（X=列, Y=逻辑行） }
    Head: TPosition;     { 当前终点 }
  end;

{ 开始选区（按下）：清旧选区，锚定新起点 }
procedure SelBegin(var ASel: TTextSelection; const APos: TPosition);

{ 拖拽扩展：更新终点 }
procedure SelExtend(var ASel: TTextSelection; const APos: TPosition);

{ 清除选区 }
procedure SelClear(var ASel: TTextSelection);

{ 归一化：Anchor 为左上角（列/行均有序） }
function SelNormalize(const ASel: TTextSelection): TTextSelection;

{ 选区是否覆盖某点（归一化后判定） }
function SelContains(const ASel: TTextSelection; const APos: TPosition): Boolean;

{ 行数组 + 选区 → 复制文本（行间 #10；行内按列切片；空选区返回 ''）。
  刀 49 契约：ALines 是「相对行数组」——ALines[0] 对应归一化 Anchor.Y
  所在逻辑行，可长于选区跨度（Head 行后截断）。实现以相对下标遍历、
  绝对逻辑行（Anchor.Y + I）判首/末行边界；绝不用数组下标冒充逻辑行号
  ——选区首行 ≠ 0 时两者错位曾致导出恒空。锚 grok text_selection.rs
  reconstruct_selection_text：行自带 block_line_idx 身份，成员判定按
  绝对行号，不依赖数组位置巧合。 }
function SelText(const ALines: array of string; const ASel: TTextSelection): string;

{ 双击选词：词边界 = ASCII 词 + CJK 逐字符（LAYOUT §7.2 P2-6）。
  返回该词字节范围 [AStart, AStart+ALen)（AStart = 0 起字节偏移）。 }
procedure SelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);

{ 三击选行：整行范围 }
procedure SelLine(const ALine: string; out AStart, ALen: Integer);

{ 显示列 → 字节偏移（ColWidthUpTo 的二分逆映射；宽字符感知）。
  列超出行宽 → 行尾字节偏移。反哺 core 候选。
  **切点落在宽字符内部时向前（高字节）取整**：半截字符不能当起点。 }
function BytePosForCol(const S: AnsiString; ACol: Integer): Integer;

{ 字节偏移 → 显示列（BytePosForCol 的逆映射）。ABytePos 落在字符内部时
  **向下取整**到前一个 grapheme 边界——半个字符没有列号可言。
  双击选词/选行走这条路：SelWord/SelLine 出的是**字节**范围，选区坐标是
  **列**，中间必须过一次换算（t13k）。 }
function ColForBytePos(const S: AnsiString; ABytePos: Integer): Integer;

{ 显示列切点 → 该切点**之后**的字节偏移（选区尾端的正确算法）。
  与 BytePosForCol 的差别只在宽字符跨切点时：本函数**向上取整到字符末尾**
  （选区含它就要含全，半个 UTF-8 字符进剪贴板是坏数据），BytePosForCol 向下
  取整（选区起点不该含它）。ACol ≤ 0 → 0。 }
function BytePosAfterCol(const S: AnsiString; ACol: Integer): Integer;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.grapheme;

procedure SelBegin(var ASel: TTextSelection; const APos: TPosition);
begin
  ASel.Active := True;
  ASel.Anchor := APos;
  ASel.Head := APos;
end;

procedure SelExtend(var ASel: TTextSelection; const APos: TPosition);
begin
  if ASel.Active then
    ASel.Head := APos;
end;

procedure SelClear(var ASel: TTextSelection);
begin
  ASel.Active := False;
end;

function SelNormalize(const ASel: TTextSelection): TTextSelection;
begin
  Result := ASel;
  if not Result.Active then
    Exit;
  if (Result.Head.Y < Result.Anchor.Y) or
    ((Result.Head.Y = Result.Anchor.Y) and (Result.Head.X < Result.Anchor.X)) then
  begin
    Result.Anchor := ASel.Head;
    Result.Head := ASel.Anchor;
  end;
end;

function SelContains(const ASel: TTextSelection; const APos: TPosition): Boolean;
var
  LSel: TTextSelection;
begin
  if not ASel.Active then
    Exit(False);
  LSel := SelNormalize(ASel);
  if (APos.Y < LSel.Anchor.Y) or (APos.Y > LSel.Head.Y) then
    Exit(False);
  if APos.Y = LSel.Anchor.Y then
    if APos.X < LSel.Anchor.X then
      Exit(False);
  if APos.Y = LSel.Head.Y then
    if APos.X > LSel.Head.X then
      Exit(False);
  Result := True;
end;

function BytePosForCol(const S: AnsiString; ACol: Integer): Integer;
var
  LPos, LWidth, LLen: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  if (ACol <= 0) or (System.Length(S) = 0) then
    Exit;
  { 单遍线性：逐 grapheme 累宽，宽超限即停（与二分语义等价，结果恒落 grapheme 边界） }
  LLen := System.Length(S);
  LPos := 0;
  LWidth := 0;
  while LPos < LLen do
  begin
    LGR := GraphemeNext(PByte(S) + LPos, LLen - LPos);
    if LGR.ByteLen <= 0 then
      Break;
    if LWidth + LGR.Width > ACol then
      Break;
    Inc(LPos, LGR.ByteLen);
    Inc(LWidth, LGR.Width);
  end;
  Result := LPos;
end;

function ColForBytePos(const S: AnsiString; ABytePos: Integer): Integer;
var
  LPos, LLen: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  if (ABytePos <= 0) or (System.Length(S) = 0) then
    Exit;
  LLen := System.Length(S);
  LPos := 0;
  { **向下取整**：只计**完整落在**切点之前的字形。切点落在这个字形内部就停。
    这与 BytePosAfterCol 的向上取整是一对，方向不能反——
    选区起点取整到字形**首**列（宽字符整字选中），尾端取整到字形**末**之后。
    锚 grok-build `endpoint_start_col` / `endpoint_end_col`（text_selection.rs
    :979-987）：「a selection whose first cell is col: the first column of the
    grapheme there, so a wide character is selected whole」。 }
  while LPos < ABytePos do
  begin
    LGR := GraphemeNext(PByte(S) + LPos, LLen - LPos);
    if LGR.ByteLen <= 0 then
      Break;
    if LPos + LGR.ByteLen > ABytePos then
      Break;
    Inc(LPos, LGR.ByteLen);
    Inc(Result, LGR.Width);
  end;
end;

function BytePosAfterCol(const S: AnsiString; ACol: Integer): Integer;
var
  LPos, LWidth, LLen: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  if (ACol <= 0) or (System.Length(S) = 0) then
    Exit;
  LLen := System.Length(S);
  LPos := 0;
  LWidth := 0;
  while LPos < LLen do
  begin
    LGR := GraphemeNext(PByte(S) + LPos, LLen - LPos);
    if LGR.ByteLen <= 0 then
      Break;
    if LWidth + LGR.Width > ACol then
    begin
      { 切点落在这个字符内部（LWidth < ACol 说明还有剩余列没走完，不是干净
        边界）：向上取整到字符末尾。LWidth = ACol 则是正好停在边界，不进这支。 }
      if LWidth < ACol then
        Inc(LPos, LGR.ByteLen);
      Break;
    end;
    Inc(LPos, LGR.ByteLen);
    Inc(LWidth, LGR.Width);
  end;
  Result := LPos;
end;

function SelText(const ALines: array of string; const ASel: TTextSelection): string;
var
  LSel: TTextSelection;
  LI, LY, LIter: Integer;
  LStart, LLen, LSlice, LTotal, LDest, LLineLen: Integer;
  LLine: string;
  LStarts: array of Integer;
  LSlices: array of Integer;
begin
  Result := '';
  if not ASel.Active then
    Exit;
  LSel := SelNormalize(ASel);
  { LI = ALines 相对下标；LY = 绝对逻辑行（ALines[0] ↔ Anchor.Y 行）。
    数组长于选区跨度时在 Head 行截断。单次 SetLength 预分配 + Move 填充，
    行边界缓存复用（填充遍不重算 BytePos）。 }
  if System.High(ALines) < 0 then
    Exit;
  System.SetLength(LStarts, System.Length(ALines));
  System.SetLength(LSlices, System.Length(ALines));
  LIter := 0;
  LTotal := 0;
  for LI := 0 to System.High(ALines) do
  begin
    LY := LSel.Anchor.Y + LI;
    if LY > LSel.Head.Y then
      Break;
    LLine := ALines[LI];
    if LY = LSel.Anchor.Y then
      LStart := BytePosForCol(LLine, LSel.Anchor.X)
    else
      LStart := 0;
    if LY = LSel.Head.Y then
      { t13k：Head.X 是**闭区间尾列** ⇒ 尾切点在 Head.X + 1 列，且宽字符跨切点
        要向上取整。旧的 `BytePosForCol(Head.X) - LStart + 1` 是「尾字节 +1
        字节」——尾列落在一个 3 字节的 CJK 上时只切到首字节，剪贴板里半个
        UTF-8 序列。单字选中（Anchor=Head=该字首列）必踩。 }
      LLen := BytePosAfterCol(LLine, LSel.Head.X + 1) - LStart
    else
      LLen := System.Length(LLine) - LStart;
    LSlice := 0;
    if LLen > 0 then
    begin
      LLineLen := System.Length(LLine);
      if LStart < LLineLen then
      begin
        LSlice := LLen;
        if LSlice > LLineLen - LStart then
          LSlice := LLineLen - LStart;
      end;
    end;
    LStarts[LIter] := LStart;
    LSlices[LIter] := LSlice;
    Inc(LTotal, LSlice);
    if LY < LSel.Head.Y then
      Inc(LTotal);
    Inc(LIter);
  end;
  if (LIter = 0) or (LTotal = 0) then
    Exit;
  System.SetLength(Result, LTotal);
  LDest := 0;
  for LI := 0 to LIter - 1 do
  begin
    LSlice := LSlices[LI];
    if LSlice > 0 then
    begin
      LLine := ALines[LI];
      System.Move(LLine[1 + LStarts[LI]], Result[1 + LDest], LSlice);
      Inc(LDest, LSlice);
    end;
    if LSel.Anchor.Y + LI < LSel.Head.Y then
    begin
      Result[1 + LDest] := #10;
      Inc(LDest);
    end;
  end;
end;

procedure SelLine(const ALine: string; out AStart, ALen: Integer);
begin
  AStart := 0;
  ALen := System.Length(ALine);
end;

procedure SelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
var
  LPos: Integer;
  LC: Byte;
  LKind: Integer;   { 0 非词；1 ASCII 词；2 CJK（UTF-8 首字节） }

  function CharKind(AIdx1: Integer): Integer;
  begin
    if (AIdx1 < 1) or (AIdx1 > System.Length(ALine)) then
      Exit(0);
    LC := System.Ord(ALine[AIdx1]);
    if LC < 128 then
    begin
      if ((LC >= 48) and (LC <= 57)) or ((LC >= 65) and (LC <= 90)) or
        ((LC >= 97) and (LC <= 122)) or (LC = 95) then
        Exit(1);
      Exit(0);
    end;
    if (LC and $C0) = $80 then
      Exit(0);   { UTF-8 连续字节：非词边界 }
    Exit(2);     { UTF-8 首字节：CJK 逐字符（与 ASCII 词不同类） }
  end;

begin
  AStart := 0;
  ALen := 0;
  if ALine = '' then
    Exit;
  AStart := BytePosForCol(ALine, ACol);   { 0-based 字节偏移 }
  LKind := CharKind(AStart + 1);
  if LKind = 0 then
    Exit;   { 起点非词（空格/标点/越界）→ 空词 }
  if LKind = 2 then
  begin
    { CJK 逐字符：不向前后粘连；收整个 UTF-8 字符（跳过连续字节） }
    ALen := 1;
    while (AStart + ALen + 1 <= System.Length(ALine)) and
      ((System.Ord(ALine[AStart + ALen + 1]) and $C0) = $80) do
      Inc(ALen);
    Exit;
  end;
  { ASCII 词：向前扩展（同类才连） }
  while AStart > 0 do
  begin
    if CharKind(AStart) <> LKind then
      Break;
    Dec(AStart);
  end;
  { 向后扩展 }
  LPos := AStart + 1;
  while (LPos + 1 <= System.Length(ALine)) and (CharKind(LPos + 1) = LKind) do
    Inc(LPos);
  ALen := LPos - AStart;
end;

end.
