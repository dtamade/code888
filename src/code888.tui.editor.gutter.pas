unit code888.tui.editor.gutter;

{**
 * editor/gutter — 编辑页 gutter 几何与行号格式化的纯函数单源。
 *
 * 自 `session.editor` 页控下沉（T3.2 同范式）：这些函数零状态、零 IO，
 * 只依赖配置终值 `TTuiEditorOptions`，却长期挂在 FROZEN 装配层上。
 * 渲染（`PaintGutter`）、鼠标列寻址（E3-T5）与门测共用同一份实现，
 * 列坐标换算与绘制口径不得分叉（E3-T2 契约）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.tui.editor.options;

{ 无分配十进制：写 ABuf（≥10 字节）返回位数（gutter 行号热路径；不留
  每行 IntToStr 的堆分配）。AValue 为负时按 0 处理（行号只用非负值；
  fail-soft 不写越界）。 }
function EditorDecToChars(AValue: Integer; ABuf: PAnsiChar): Integer;

{ gutter 宽（显示列）单源（E3-T2 起）：行号位数 + `GutterPad`；
  `SignColumn` 关时变更标记列不存在，pad=0 且符号列开时单独留 1 列
  （符号不压行号/正文）；两列都关时整栏为 0（pad 是间距不单独占宽）；
  行号开时下限 3；正文至少留 8 列否则整栏让位正文（0）。 }
function EditorGutterWidthFor(AWidth, ALineCount: Integer;
  const AOpts: TTuiEditorOptions): Integer;

{ 无配置入口（E4：与 E3 逐字节同宽）；真实装配走 `EditorGutterWidthFor`。 }
function EditorGutterWidth(AWidth, ALineCount: Integer): Integer;

implementation

function EditorDecToChars(AValue: Integer; ABuf: PAnsiChar): Integer;
var
  LDigits: array[0..9] of AnsiChar;
  LN, LI: Integer;
begin
  if AValue < 0 then
    AValue := 0;
  LN := 0;
  repeat
    LDigits[LN] := AnsiChar(Ord('0') + (AValue mod 10));
    AValue := AValue div 10;
    Inc(LN);
  until (AValue = 0) or (LN = 10);
  for LI := 1 to LN do
    (ABuf + LI - 1)^ := LDigits[LN - LI];
  Result := LN;
end;

function EditorGutterWidthFor(AWidth, ALineCount: Integer;
  const AOpts: TTuiEditorOptions): Integer;
var
  LDigits: array[0..11] of AnsiChar;
begin
  Result := 0;
  { 行号与符号列都关 = gutter 不存在；pad 是 gutter 与正文的间距，不单独占宽。 }
  if not (AOpts.LineNumbers or AOpts.SignColumn) then
    Exit;
  if AOpts.LineNumbers then
    Result := EditorDecToChars(ALineCount, @LDigits[0]);
  if AOpts.SignColumn then
  begin
    if Result = 0 then
      Result := 1                    { 只画符号列 }
    else if AOpts.GutterPad = 0 then
      Inc(Result);                   { 符号列不压行号 }
  end;
  Inc(Result, AOpts.GutterPad);
  if AOpts.LineNumbers and (Result < 3) then
    Result := 3;
  if AWidth - Result < 8 then
    Result := 0;
end;

function EditorGutterWidth(AWidth, ALineCount: Integer): Integer;
begin
  Result := EditorGutterWidthFor(AWidth, ALineCount, EditorOptionsDefault);
end;

end.
