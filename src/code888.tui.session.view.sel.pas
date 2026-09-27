{ 刀 8（S45j）—— 文本选区判据窄口。

  持有什么：**什么都不持**。八件全是薄转发到 `code888.tui.selection` 的
    纯面（归一化 / 取文本 / 起选 / 扩选 / 清空 / 取词 / 取行 / 位点）。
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

procedure SessionViewSelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);

procedure SessionViewSelLine(const ALine: string; out AStart, ALen: Integer);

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

procedure SessionViewSelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
begin
  SelWord(ALine, ACol, AStart, ALen);
end;

procedure SessionViewSelLine(const ALine: string; out AStart, ALen: Integer);
begin
  SelLine(ALine, AStart, ALen);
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
