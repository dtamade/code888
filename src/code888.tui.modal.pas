unit code888.tui.modal;

{**
 * M13 modal — 可复用模态窗体外壳 + 统一滚动条接线（docs/tui/MODAL.md）。
 *
 * 外壳几何纯函数（居中 + 底锚 + 钳制），滚动数学全部委托
 * code888.tui.scroll（core IScrollbar），本单元零自研滚动几何。
 * 字形按用户模态 ASCII：轨 '│' + 拇指 '█'（前景式 Popup token）；
 * 无滚动时槽位 1 列还给内容。主区 x=118 的 ○/●/↑↓ 是会话轮次轨，
 * 不是滚动条，不走本单元。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.style,
  nextpas.core.tui.borders,
  nextpas.core.tui.widget.scrollbar,
  nextpas.core.text.width,
  code888.tui.theme,
  code888.tui.scroll;

type
  TModalGeom = record
    BoxW, BoxH, X, Y, ViewH, ContentW: Integer;
    NeedScroll: Boolean;
  end;

{ 纯几何：居中 + 底锚 + 钳制；BoxH = 可见内容 + 6（顶/题/上隔/下隔/动作/底） }
function ModalGeom(AScrollX, AScrollW, AScrollBottom, AScrollY: Integer;
  AMaxW, AMaxVisible, AContentN: Integer): TModalGeom;
function ModalClampOffset(ATotal: Integer; AVisible: Integer;
  AOffset: Int64): Int64;
function ModalTrackRect(const AGeom: TModalGeom): TRect;
function ModalThumbStart(ATotal: Int64; AVisible, ATrackH: Integer;
  AOffset: Int64): Integer;
function ModalThumbSize(ATotal: Int64; AVisible, ATrackH: Integer): Integer;
function ModalHit(const AGeom: TModalGeom; ATotal: Int64; AVisible: Integer;
  AOffset: Int64; AX, AY: Integer): TuiScrollHit;

{ 顶框 + 标题 + [x] + 上分隔 + 内容行侧框（内容 interior 归调用方） }
procedure ModalRenderBox(ABuf: TBuffer; const AGeom: TModalGeom;
  const ATitle: string; const ATheme: TTuiTheme);
{ 下分隔 + 居中动作 + 底框 }
procedure ModalRenderFooter(ABuf: TBuffer; const AGeom: TModalGeom;
  const AAction: string; ASelected: Boolean; const ATheme: TTuiTheme);
{ 轨 │ + 拇指 █（无滚动时 no-op，槽位已还给内容） }
procedure ModalRenderTrack(ABuf: TBuffer; const AGeom: TModalGeom;
  ATotal: Int64; AOffset: Int64; const ATheme: TTuiTheme);

implementation

const
  kModalMinW = 20;
  kModalChromeH = 6;

function ModalGeom(AScrollX, AScrollW, AScrollBottom, AScrollY: Integer;
  AMaxW, AMaxVisible, AContentN: Integer): TModalGeom;
var
  LVis: Integer;
begin
  Result.BoxW := AScrollW;
  if Result.BoxW > AMaxW then
    Result.BoxW := AMaxW;
  if Result.BoxW < kModalMinW then
    Result.BoxW := kModalMinW;
  if Result.BoxW > AScrollW then
    Result.BoxW := AScrollW;
  Result.X := AScrollX + (AScrollW - Result.BoxW) div 2;
  if Result.X < AScrollX then
    Result.X := AScrollX;
  LVis := AContentN;
  if LVis > AMaxVisible then
    LVis := AMaxVisible;
  if LVis < 0 then
    LVis := 0;
  Result.ViewH := LVis;
  Result.NeedScroll := AContentN > LVis;
  Result.BoxH := LVis + kModalChromeH;
  Result.ContentW := Result.BoxW - 2;
  if Result.NeedScroll then
    Dec(Result.ContentW);
  Result.Y := AScrollBottom - Result.BoxH - 1;
  if Result.Y < AScrollY then
    Result.Y := AScrollY;
end;

function ModalRegion(ATotal: Int64; AVisible: Integer;
  AOffset: Int64): TuiScrollRegion;
begin
  Result.Total := ATotal;
  Result.Visible := AVisible;
  Result.Offset := AOffset;
end;

function ModalClampOffset(ATotal: Integer; AVisible: Integer;
  AOffset: Int64): Int64;
var
  C: TuiScrollCtrl;
begin
  C := TuiScrollCtrl.Create;
  try
    Result := C.Clamped(ModalRegion(ATotal, AVisible, AOffset));
  finally
    C.Free;
  end;
end;

function ModalTrackRect(const AGeom: TModalGeom): TRect;
begin
  if (not AGeom.NeedScroll) or (AGeom.ViewH <= 0) then
  begin
    Result := TRect.Make(0, 0, 0, 0);
    Exit;
  end;
  Result := TRect.Make(AGeom.X + AGeom.BoxW - 2, AGeom.Y + 3, 1,
    AGeom.ViewH);
end;

function ModalThumbStart(ATotal: Int64; AVisible, ATrackH: Integer;
  AOffset: Int64): Integer;
var
  C: TuiScrollCtrl;
begin
  C := TuiScrollCtrl.Create;
  try
    Result := C.ThumbStart(ModalRegion(ATotal, AVisible, AOffset), ATrackH);
  finally
    C.Free;
  end;
end;

function ModalThumbSize(ATotal: Int64; AVisible, ATrackH: Integer): Integer;
var
  C: TuiScrollCtrl;
begin
  C := TuiScrollCtrl.Create;
  try
    Result := C.ThumbSize(ModalRegion(ATotal, AVisible, 0), ATrackH);
  finally
    C.Free;
  end;
end;

function ModalHit(const AGeom: TModalGeom; ATotal: Int64; AVisible: Integer;
  AOffset: Int64; AX, AY: Integer): TuiScrollHit;
var
  C: TuiScrollCtrl;
  T: TRect;
begin
  Result := shNone;
  if not AGeom.NeedScroll then
    Exit;
  T := ModalTrackRect(AGeom);
  if AX <> T.X then
    Exit;
  C := TuiScrollCtrl.Create;
  try
    Result := C.Hit(ModalRegion(ATotal, AVisible, AOffset), T, AY);
  finally
    C.Free;
  end;
end;

procedure ModalRenderBox(ABuf: TBuffer; const AGeom: TModalGeom;
  const ATitle: string; const ATheme: TTuiTheme);
var
  BS: TBorderSet;
  LBorder, LTitleSt, LBg, LClose: TStyle;
  I, X0, X1, Y, TitleMax, CloseX: Integer;
  LTitle: string;
begin
  BS := BorderSetRounded;
  LBorder := StyleFgBg(ATheme.Popup.Border, ATheme.Popup.Background);
  LTitleSt := StyleFgBg(ATheme.Popup.Title, ATheme.Popup.Background);
  LClose := StyleFgBg(ATheme.Popup.ButtonNormal, ATheme.Popup.Background);
  LBg := StyleBg(ATheme.Popup.Background);
  X0 := AGeom.X;
  X1 := AGeom.X + AGeom.BoxW - 1;
  Y := AGeom.Y;
  ABuf.SetString(X0, Y, BS.TopLeft, LBorder);
  for I := X0 + 1 to X1 - 1 do
    ABuf.SetString(I, Y, BS.Horizontal, LBorder);
  ABuf.SetString(X1, Y, BS.TopRight, LBorder);
  ABuf.SetString(X0, Y + 1, BS.Vertical, LBorder);
  ABuf.FillRect(TRect.Make(X0 + 1, Y + 1, AGeom.BoxW - 2, 1), ' ', LBg);
  TitleMax := AGeom.BoxW - 7;
  if TitleMax < 0 then
    TitleMax := 0;
  LTitle := ATitle;
  if Integer(StringDisplayWidth(LTitle)) > TitleMax then
    LTitle := TruncateToWidth(LTitle, TitleMax);
  if LTitle <> '' then
    ABuf.SetString(X0 + 2, Y + 1, LTitle, LTitleSt);
  CloseX := X1 - 3;
  ABuf.SetString(CloseX, Y + 1, '[x]', LClose);
  ABuf.SetString(X1, Y + 1, BS.Vertical, LBorder);
  ABuf.SetString(X0, Y + 2, BS.LeftT, LBorder);
  for I := X0 + 1 to X1 - 1 do
    ABuf.SetString(I, Y + 2, BS.Horizontal, LBorder);
  ABuf.SetString(X1, Y + 2, BS.RightT, LBorder);
  for I := 0 to AGeom.ViewH - 1 do
  begin
    ABuf.SetString(X0, Y + 3 + I, BS.Vertical, LBorder);
    ABuf.SetString(X1, Y + 3 + I, BS.Vertical, LBorder);
  end;
end;

procedure ModalRenderFooter(ABuf: TBuffer; const AGeom: TModalGeom;
  const AAction: string; ASelected: Boolean; const ATheme: TTuiTheme);
var
  BS: TBorderSet;
  LBorder, LBg, LAct: TStyle;
  I, X0, X1, SepY, ActY, BotY, Avail, StartX: Integer;
  LText: string;
begin
  BS := BorderSetRounded;
  LBorder := StyleFgBg(ATheme.Popup.Border, ATheme.Popup.Background);
  LBg := StyleBg(ATheme.Popup.Background);
  if ASelected then
    LAct := StyleFgBg(ATheme.Popup.ButtonSelected, ATheme.Popup.Background)
  else
    LAct := StyleFgBg(ATheme.Popup.ButtonNormal, ATheme.Popup.Background);
  X0 := AGeom.X;
  X1 := AGeom.X + AGeom.BoxW - 1;
  SepY := AGeom.Y + 3 + AGeom.ViewH;
  ActY := SepY + 1;
  BotY := SepY + 2;
  ABuf.SetString(X0, SepY, BS.LeftT, LBorder);
  for I := X0 + 1 to X1 - 1 do
    ABuf.SetString(I, SepY, BS.Horizontal, LBorder);
  ABuf.SetString(X1, SepY, BS.RightT, LBorder);
  ABuf.SetString(X0, ActY, BS.Vertical, LBorder);
  ABuf.FillRect(TRect.Make(X0 + 1, ActY, AGeom.BoxW - 2, 1), ' ', LBg);
  Avail := AGeom.BoxW - 2;
  LText := AAction;
  if Integer(StringDisplayWidth(LText)) > Avail then
    LText := TruncateToWidth(LText, Avail);
  StartX := X0 + 1 + (Avail - Integer(StringDisplayWidth(LText))) div 2;
  if LText <> '' then
    ABuf.SetString(StartX, ActY, LText, LAct);
  ABuf.SetString(X1, ActY, BS.Vertical, LBorder);
  ABuf.SetString(X0, BotY, BS.BottomLeft, LBorder);
  for I := X0 + 1 to X1 - 1 do
    ABuf.SetString(I, BotY, BS.Horizontal, LBorder);
  ABuf.SetString(X1, BotY, BS.BottomRight, LBorder);
end;

procedure ModalRenderTrack(ABuf: TBuffer; const AGeom: TModalGeom;
  ATotal: Int64; AOffset: Int64; const ATheme: TTuiTheme);
var
  C: TuiScrollCtrl;
  R: TuiScrollRegion;
  T: TRect;
  LTrack, LThumb: TStyle;
  TS, TSz, I: Integer;
begin
  if (not AGeom.NeedScroll) or (AGeom.ViewH <= 0) then
    Exit;
  T := ModalTrackRect(AGeom);
  C := TuiScrollCtrl.Create;
  try
    R := ModalRegion(ATotal, AGeom.ViewH, AOffset);
    TS := C.ThumbStart(R, T.Height);
    TSz := C.ThumbSize(R, T.Height);
  finally
    C.Free;
  end;
  LTrack := StyleFgBg(ATheme.Popup.Scrollbar, ATheme.Popup.Background);
  LThumb := StyleFgBg(ATheme.Popup.ScrollbarThumb, ATheme.Popup.Background);
  for I := 0 to T.Height - 1 do
    if (I >= TS) and (I < TS + TSz) then
      ABuf.SetString(T.X, T.Y + I, '█', LThumb)
    else
      ABuf.SetString(T.X, T.Y + I, '│', LTrack);
end;

end.
