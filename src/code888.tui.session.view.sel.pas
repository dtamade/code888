{ 刀 8（S45j）—— 文本选区判据窄口。

  持有什么：**什么都不持**。八件全是薄转发到 `code888.tui.selection` 的
    纯面（归一化 / 取文本 / 起选 / 扩选 / 清空 / 取词 / 取行 / 位点；取词
    取行走**列**口径，见下）。
  不持有什么：选区的**状态**（在 `pointerctl` 自持的 `FSelection`）。

  纯度：选区判据单源在 `code888.tui.selection`，本单元零自有决策——它的
    存在意义是让渲染面不直调叶单元（t17b 起的既定分层）。
}
unit code888.tui.session.view.sel;

interface

uses
  code888.tui.selection,
  nextpas.core.tui.base;

{ t17b：selection 纯函数窄口（session 不直引 selection 叶单元）。 }
function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;

function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;

procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);

procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);

procedure SessionViewSelClear(var ASel: TTextSelection);

{ t13k：**列**坐标的双击选词 / 选行——选区 X 是列，所以窄口只出**列**范围。
  旧窄口出的是**字节**范围（`SelWord`/`SelLine` 的口径），调用方拿字节当列
  用，在任何含 CJK 的行上都会错位（'ab中文cd' 双击 文：字节 5..7 当列用 ⇒
  选中 列5..7 = 文的右半 + cd，正确是 列4..5），t13k 已连同字节版窄口一并退役。
  字节↔列换算单源在 `code888.tui.selection`（`ColForBytePos` / `BytePosAfterCol`）。 }
procedure SessionViewSelWordCols(const ALine: string; ACol: Integer;
  out AFromCol, AToCol: Integer);

procedure SessionViewSelLineCols(const ALine: string;
  out AFromCol, AToCol: Integer);

function SessionViewSelPos(AX, AY: Integer): TPosition;

implementation

function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;
begin
  Result := SelNormalize(ASel);
end;

function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;
begin
  Result := SelText(ALines, ASel);
end;

procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);
begin
  SelBegin(ASel, APos);
end;

procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);
begin
  SelExtend(ASel, APos);
end;

procedure SessionViewSelClear(var ASel: TTextSelection);
begin
  SelClear(ASel);
end;

procedure SessionViewSelWordCols(const ALine: string; ACol: Integer;
  out AFromCol, AToCol: Integer);
var
  LStart, LLen: Integer;
begin
  AFromCol := 0;
  AToCol := -1;
  SelWord(ALine, ACol, LStart, LLen);
  if LLen <= 0 then
    Exit;
  AFromCol := ColForBytePos(ALine, LStart);
  { 尾端是闭区间列：字节尾切点换算成列后再退一列（那一列已被含在内）。 }
  AToCol := ColForBytePos(ALine, LStart + LLen) - 1;
  if AToCol < AFromCol then
    AToCol := AFromCol;
end;

procedure SessionViewSelLineCols(const ALine: string;
  out AFromCol, AToCol: Integer);
begin
  AFromCol := 0;
  { 整行显示宽 - 1 = 最后一列。旧的 `System.Length(ALine) - 1` 是**字节**长
    - 1：'中文' 得 5，而最后一列是 3 ⇒ 三击多选 2 列（超出行尾，复制也错）。 }
  AToCol := ColForBytePos(ALine, System.Length(ALine)) - 1;
  if AToCol < 0 then
    AToCol := 0;
end;

function SessionViewSelPos(AX, AY: Integer): TPosition;
begin
  if AX < 0 then
    AX := 0;
  if AY < 0 then
    AY := 0;
  Result := PositionMake(Word(AX), Word(AY));
end;

end.
