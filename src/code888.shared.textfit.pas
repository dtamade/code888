unit code888.shared.textfit;

{**
 * 截断单源（T3.8）：按【显示列】整字素裁剪 + 省略号标记。
 *
 * 原实现寄居 `tui.session.view.geom.ClipToWidthEllipsis`（session 域），
 * `tui.session.view.status`（R-B13 状态行）与 `tui.statusproc`（StatusResolve）
 * 各自重写同一算法——三份表。本单元把算法下沉 L1 底座，任何层（tui
 * session/view/feature、workspace、server）可同源消费；`view.geom` 保留同名
 * 一行转发（历史调用零改）。
 *
 * 语义：`AMaxCols <= 0` → ''；未超宽逐字节原样（零扰动）；超宽裁到
 * `AMaxCols-1` 列 + '…'（省略号占 1 列，结果显示宽 ≤ AMaxCols）；
 * `AMaxCols = 1` → '…'。算法只调用 core `text.width.TruncateToWidth`
 * （整字素边界，不撕 UTF-8 / CJK / emoji）。
 *
 * 纯函数、零 IO、零 code888 依赖（L1 叶）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

{ 按显示列截断 + 省略号（结果显示宽 ≤ AMaxCols；不超宽原样返回）。 }
function TuiEllipsize(const AText: string; AMaxCols: Integer): string;

implementation

uses
  nextpas.core.text.width;

function TuiEllipsize(const AText: string; AMaxCols: Integer): string;
begin
  if AMaxCols <= 0 then
    Exit('');
  if AText = '' then
    Exit('');
  if Integer(StringDisplayWidth(AText)) <= AMaxCols then
    Exit(AText);
  if AMaxCols <= 1 then
    Exit('…');
  { 省略号占一列：先收一列再补 '…'，保证结果显示宽 ≤ AMaxCols。 }
  Result := TruncateToWidth(AText, AMaxCols - 1) + '…';
end;

end.
