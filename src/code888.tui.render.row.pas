unit code888.tui.render.row;

{**
 * 行拼装与装饰——旧入口转发壳（E3-T3 W2a 单源收敛）。
 * 唯一行绘制实现已迁入 `code888.tui.rowrender`（`TuiRowWrite` /
 * `TuiRowWriteMapped`：token 分色 + 选区反色 + 字素边界吸附 + 列映射窗口）。
 * 本单元只保留旧签名 `RenderRow` 作兼容转发（deprecated，一版），供门测
 * F29 夹具与旧调用点使用；生产渲染路径（render.pas / session.editor）直调
 * `TRowRenderService`，不经本单元。
 *
 * 等价锚：`RenderRow(..., ALeftX)` → `TuiRowWrite(..., AWidth=0, AFill=False)`；
 * `AWidth ≤ 0` = 整行映射，与旧实现逐字节等价（test_rowrender 等价安全网腿）。
 * 反色单源：`RenderRowInvertStyle` 转发 `TuiRowInvertStyle`。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  code888.tui.scrollback.types,
  code888.tui.syntax,
  code888.tui.theme,
  code888.tui.rowrender;

type
  { 列映射复用池：与行渲染服务同一类型（跨单元别名，禁第二套定义）。 }
  TColMapArray = code888.tui.rowrender.TColMapArray;

{ 反色：交换前景/背景（转发 rowrender.TuiRowInvertStyle 单源） }
function RenderRowInvertStyle(const A: TStyle): TStyle;

{ 旧入口兼容转发：构建零拷贝行视图 → TuiRowWrite（AWidth=0 整行映射）。
  ALeftX = 主列左缘（左树在场时 = 32，无左树 = 0）。 }
procedure RenderRow(ABuf: TBuffer; ARow: Integer;
  const AView: TScrollbackViewLine; const ABase: TStyle;
  const ASyntax: array of TTuiSyntaxStyle; var AColMap: TColMapArray;
  ALeftX: Integer = 0);

implementation

function RenderRowInvertStyle(const A: TStyle): TStyle;
begin
  Result := TuiRowInvertStyle(A);
end;

procedure RenderRow(ABuf: TBuffer; ARow: Integer;
  const AView: TScrollbackViewLine; const ABase: TStyle;
  const ASyntax: array of TTuiSyntaxStyle; var AColMap: TColMapArray;
  ALeftX: Integer);
var
  LRow: TTuiRowView;
begin
  LRow := Default(TTuiRowView);
  LRow.P := PAnsiChar(AView.Text);
  LRow.Len := System.Length(AView.Text);
  if System.Length(AView.Tokens) > 0 then
  begin
    LRow.Tokens := @AView.Tokens[0];
    LRow.TokCount := System.Length(AView.Tokens);
  end;
  if System.Length(AView.SelRuns) > 0 then
  begin
    { 布局同构（CONTRACT §49B 冻结：ColFrom/ColTo 两字段同序同宽），
      零拷贝别名借用，仅本次调用读。 }
    LRow.SelRuns := PTuiSelRun(@AView.SelRuns[0]);
    LRow.SelCount := System.Length(AView.SelRuns);
    LRow.SelHash := TuiSelRunsHash(LRow.SelRuns, LRow.SelCount);
  end
  else
    LRow.SelHash := TuiSelRunsHash(nil, 0);
  LRow.Source := rsScrollback;
  LRow.SourceTag := 0;
  LRow.Lang := lgNone;
  LRow.TokGen := 0;
  LRow.TokId := TuiRowTokId(AView.BlockIndex, AView.LogicalLine, AView.SegIdx);
  LRow.CaretByte := -1;
  TuiRowWrite(ABuf, ARow, ALeftX, 0, LRow, ABase, ASyntax, AColMap, False);
end;

end.
