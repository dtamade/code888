unit code888.tui.session.view;

{**
 * 浮层几何 + 显示宽截断单源（session 渲染剥离）。
 * 宽钳制 Min(ScrollW,AMaxW[,AMinW]) + X 居中；CenterBox = Y 居中，
 * BottomBox = Y 底锚 Bottom-H-1；均钳制不越上缘。
 * 截断复用 core 原语；窄路零拷贝直返，宽路一次截断一次拷贝。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.base,
  code888.tui.layout;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function ClipToWidth(const S: string; AWidth: Integer): string;
function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;

implementation

uses
  nextpas.core.text.width;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
begin
  ABoxW := ALayout.Scrollback.Width;
  if ABoxW > AMaxW then
    ABoxW := AMaxW;
  if ABoxW < AMinW then
    ABoxW := AMinW;
  AX := ALayout.Scrollback.X + (ALayout.Scrollback.Width - ABoxW) div 2;
  if AX < ALayout.Scrollback.X then
    AX := ALayout.Scrollback.X;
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