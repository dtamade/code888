{ 刀 8（S45j）—— 浮层几何与显示宽截断**共享原语**。

  T4 去向（见 docs/tui/view-ruling.md TUI view 裁决表 #4）：merge→coord；
  浮层几何与坐标同源，geom 并回后一行转发；T4 只加注释不移实现（跨单元调用
  搬移 churn 大，留待收敛执行层）；本单元不改逻辑；REMOVAL_IN：无（待并回）。

  持有什么：**什么都不持**——五个纯函数（宽度钳制 + X 居中 / Y 居中 / Y 底锚 /
    按宽截断 / 按宽截断加省略号），无状态、无资源、无异常逃逸。
  不持有什么：任何关注点知识。它不知道 slash 菜单、抽屉、工作台、复核的
    存在，只认 `TTuiLayout` 的 rect 与一串字符串。

  纯度：宽计算复用 core 的 `StringDisplayWidth` / `TruncateToWidth`；钳制与
    居中的判据是本单元唯一的自有决策。

  三仓对照：共享原语层必须小到几十~百行（codex `render/line_utils.rs`
    76 行 / opencode `util/` 最大 193 行 / grok-build `render/line_utils.rs`
    503 行）——`session.view` 原本 3164 行，共享面占了 3164 是病根。
}
unit code888.tui.session.view.geom;

interface

uses
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.scroll,
  nextpas.core.text,
  nextpas.core.text.width,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer;

{ L3 浮层几何单源：BoxWidthX/CenterBox/BottomBox 宽度语义委托 ModalGeom
  （min(主列,AMaxW) → kModalMinW 地板 → .min(主列) 防反撑爆 + X 居中）；
  本三件仅保留 AMinW 兼容地板与 Y 定位（CenterBox 居中/BottomBox 底锚，
  ModalGeom 只有底锚无居中），零自有钳制。REMOVAL_IN 0.2.0。 }
procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer); deprecated 'use ModalGeom (REMOVAL_IN 0.2.0)';

function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect; deprecated 'use ModalGeom (REMOVAL_IN 0.2.0)';

function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect; deprecated 'use ModalGeom (REMOVAL_IN 0.2.0)';

function ClipToWidth(const S: string; AWidth: Integer): string;

function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;

implementation

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
var
  LG: TModalGeom;
begin
  { 浮层几何单源委托（L3）：宽度与 X 居中语义与 ModalGeom 同源；AMinW 仅作
    兼容地板（ModalGeom 地板为 kModalMinW=20；AMinW=0 调用与 ModalGeom 逐字节
    一致，W=10 窄扫已 pin）。 }
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, AMaxW, MaxInt, MaxInt);
  ABoxW := LG.BoxW;
  AX := LG.X;
  if ABoxW < AMinW then
  begin
    ABoxW := AMinW;
    AX := ALayout.Scrollback.X + (ALayout.Scrollback.Width - ABoxW) div 2;
    if AX < ALayout.Scrollback.X then
      AX := ALayout.Scrollback.X;
  end;
end;

function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Y +
    (ALayout.Scrollback.Height - ABoxH) div 2;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Bottom - ABoxH - 1;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function ClipToWidth(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
    Result := TruncateToWidth(S, AWidth)
  else
    Result := S;
end;

function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
  begin
    { 省略号占一列：先收一列再补 '…'，保证结果显示宽 ≤ AWidth }
    if AWidth <= 1 then
      Exit('…');
    Result := TruncateToWidth(S, AWidth - 1) + '…';
  end
  else
    Result := S;
end;

end.
