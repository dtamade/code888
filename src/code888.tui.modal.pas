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

{ 弹出列表的可见首项（**纯函数、零状态**）。三仓同形：
  - codex `bottom_pane/scroll_state.rs:124-140` `ensure_visible`（O(1) 最小滚动）
  - opencode `component/prompt/autocomplete.tsx:541-551` `moveTo`（越界才动）
  - grok-build `views/file_search/state.rs:322-331` 同形 `ensure_visible`
  三家都是**贴边、只滚一行、零边距、不居中**——grok 的 completion/slash 走
  「居中」，但那是长列表键盘导航；4 行高的弹出面板按居中每按一次 ↓ 整列抖一下。
  **不变式**：`0 <= Top <= ATotal - AVisible` 且 `ASel ∈ [Top, Top+AVisible)`。
  调用方必须把**渲染循环用的那个 Visible 原样传进来**（grok `completion_dropdown`
  的 `MAX_VISIBLE_ROWS` 同时当高度和 visible 用，两处恒等）；传错高度 =
  选中项出屏。三仓都强调「数据变了要重置/夹紧」：本函数自带 ASel/ATotal 双向
  夹紧，所以调用方**不必**另存 Top 字段，也就不会有陈旧值。 }
function ModalListTop(ASel, AVisible, ATotal: Integer): Integer;

{ 顶框 + 标题 + [x] + 上分隔 + 内容行侧框（内容 interior 归调用方） }
procedure ModalRenderBox(ABuf: TBuffer; const AGeom: TModalGeom;
  const ATitle: string; const ATheme: TTuiTheme;
  AShowClose: Boolean = True; const ARightText: string = '');
{ R-B33：多按钮底栏（居中；选中反色；可选 scope 行在按钮下方）。 }
procedure ModalRenderButtons(ABuf: TBuffer; const AGeom: TModalGeom;
  const ALabels: array of string; ASelected: Integer; const AScope: string;
  const ATheme: TTuiTheme);
{ 下分隔 + 居中动作 + 底框 }
procedure ModalRenderFooter(ABuf: TBuffer; const AGeom: TModalGeom;
  const AAction: string; ASelected: Boolean; const ATheme: TTuiTheme);
{ R-B71：底栏「按钮」点中判定（纯函数；底栏是 `[a]  [b] …` 括号组串）。
  AXRel = 点击列 - 内容左缘（AGeom.X+1）；AContentW = AGeom.BoxW-2。
  与 ModalRenderFooter 的居中/截断逐字节同源：整串居中，超宽
  TruncateToWidth；截断区/空隙 → -1（宁可不响应）。
  AIndex = 第几个括号组（0 基）；ALabel = 该组内文字（不带方括号）。 }
function ModalFooterButtonHit(const AText: string; AContentW, AXRel: Integer;
  out ALabel: string): Integer;
{ 轨 │ + 拇指 █（无滚动时 no-op，槽位已还给内容） }
procedure ModalRenderTrack(ABuf: TBuffer; const AGeom: TModalGeom;
  ATotal: Int64; AOffset: Int64; const ATheme: TTuiTheme);

implementation

const
  kModalMinW = 20;
  kModalChromeH = 6;

{ G12 复用单例：Modal* 五函数原每次 Create…Free，键路高频重复分配；
  控制器无状态（每次经 Bar() 全量配 Total/Visible/Offset），单例复用
  零语义变更；首个暖机后零新增分配（门测零分配项直驱）。 }
var
  GModalScroll: TuiScrollCtrl = nil;

function ModalShared: TuiScrollCtrl;
begin
  if GModalScroll = nil then
    GModalScroll := TuiScrollCtrl.Create;
  Result := GModalScroll;
end;

function ModalGeom(AScrollX, AScrollW, AScrollBottom, AScrollY: Integer;
  AMaxW, AMaxVisible, AContentN: Integer): TModalGeom;
var
  LVis, LAvail: Integer;
begin
  { 浮层几何单源（L3）：BoxWidthX/CenterBox/BottomBox 语义收敛到本函数；
    宽按 min(主列,AMaxW) 钳制，最窄 kModalMinW，最后 .min(主列) 防
    min_width 反撑爆窄终端（grok compute_modal_dims 形态，本仓 Pascal 纯面）。 }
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
  { t13g：按**可用高度**再钳一道。`Y := Bottom - BoxH - 1` 只在 BoxH 装得下时
    才保证 Y ≥ ScrollY；装不下时钳 Y 会让整框**下溢**，底部的动作行被静默裁掉
    （矮终端最明显：AMaxVisible 9 + chrome 6 = 15 行，而 short 布局的
    scrollback 可用高只有个位数）。这里先把内容行数收到装得下为止。 }
  LAvail := AScrollBottom - AScrollY - 1;
  if LVis + kModalChromeH > LAvail then
  begin
    LVis := LAvail - kModalChromeH;
    if LVis < 0 then
      LVis := 0;
  end;
  Result.ViewH := LVis;
  Result.NeedScroll := AContentN > LVis;
  Result.BoxH := LVis + kModalChromeH;
  Result.ContentW := Result.BoxW - 2;
  if Result.ContentW < 0 then
    Result.ContentW := 0;
  if Result.NeedScroll then
    Dec(Result.ContentW);
  if Result.ContentW < 0 then
    Result.ContentW := 0;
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
begin
  Result := ModalShared.Clamped(ModalRegion(ATotal, AVisible, AOffset));
end;

function ModalListTop(ASel, AVisible, ATotal: Integer): Integer;
var
  LTop, LMaxTop, LSel: Integer;
begin
  { 退化几何：不画就没有「可见区」，首项恒 0（不是 1/负数）。三仓都为此单列
    用例（grok `slash_dropdown.rs:634-666 tiny_geometry_never_panics_or_hangs`）。 }
  if (AVisible <= 0) or (ATotal <= 0) then
    Exit(0);
  if ATotal <= AVisible then
    Exit(0);
  LSel := ASel;
  if LSel < 0 then
    LSel := 0
  else if LSel >= ATotal then
    LSel := ATotal - 1;
  LTop := 0;
  if LSel < LTop then
    LTop := LSel
  else if LSel >= LTop + AVisible then
    { 贴边：选中项落在可视区最后一行（codex `sel + 1 - visible_rows`） }
    LTop := LSel + 1 - AVisible;
  LMaxTop := ATotal - AVisible;
  if LTop > LMaxTop then
    LTop := LMaxTop;
  if LTop < 0 then
    LTop := 0;
  Result := LTop;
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
begin
  Result := ModalShared.ThumbStart(ModalRegion(ATotal, AVisible, AOffset),
    ATrackH);
end;

function ModalThumbSize(ATotal: Int64; AVisible, ATrackH: Integer): Integer;
begin
  Result := ModalShared.ThumbSize(ModalRegion(ATotal, AVisible, 0), ATrackH);
end;

function ModalHit(const AGeom: TModalGeom; ATotal: Int64; AVisible: Integer;
  AOffset: Int64; AX, AY: Integer): TuiScrollHit;
var
  T: TRect;
begin
  Result := shNone;
  if not AGeom.NeedScroll then
    Exit;
  T := ModalTrackRect(AGeom);
  if AX <> T.X then
    Exit;
  Result := ModalShared.Hit(ModalRegion(ATotal, AVisible, AOffset), T, AY);
end;

procedure ModalRenderBox(ABuf: TBuffer; const AGeom: TModalGeom;
  const ATitle: string; const ATheme: TTuiTheme;
  AShowClose: Boolean; const ARightText: string);
var
  BS: TBorderSet;
  LBorder, LTitleSt, LBg, LClose, LRight: TStyle;
  I, X0, X1, Y, TitleMax, CloseX, RightX: Integer;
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
  TitleMax := AGeom.BoxW - 4;
  if AShowClose then
    Dec(TitleMax, 3);
  if ARightText <> '' then
    Dec(TitleMax, Integer(StringDisplayWidth(ARightText)) + 1);
  if TitleMax < 0 then
    TitleMax := 0;
  LTitle := ATitle;
  if Integer(StringDisplayWidth(LTitle)) > TitleMax then
    LTitle := TruncateToWidth(LTitle, TitleMax);
  if LTitle <> '' then
    ABuf.SetString(X0 + 2, Y + 1, LTitle, LTitleSt);
  if AShowClose then
  begin
    CloseX := X1 - 3;
    ABuf.SetString(CloseX, Y + 1, '[x]', LClose);
  end;
  if ARightText <> '' then
  begin
    LRight := StyleFgBg(ATheme.Popup.ButtonNormal, ATheme.Popup.Background);
    RightX := X1 - 1 - Integer(StringDisplayWidth(ARightText));
    if RightX < X0 + 2 then
      RightX := X0 + 2;
    ABuf.SetString(RightX, Y + 1, ARightText, LRight);
  end;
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

function ModalFooterButtonHit(const AText: string; AContentW, AXRel: Integer;
  out ALabel: string): Integer;
var
  LText: string;
  LW, LStart, LRel, LI, LOpen, LN: Integer;
begin
  Result := -1;
  ALabel := '';
  if (AContentW <= 0) or (AText = '') then
    Exit;
  LText := AText;
  LW := Integer(StringDisplayWidth(LText));
  if LW > AContentW then
  begin
    LText := TruncateToWidth(LText, AContentW);
    LW := AContentW;
  end;
  LStart := (AContentW - LW) div 2;
  LRel := AXRel - LStart;
  if (LRel < 0) or (LRel >= LW) then
    Exit;
  { 逐字符扫（底栏标签是 ASCII，字节下标 = 显示列）；遇 '[' 记组首，
    ']' 收组。组的可见区间 = [组首-1, 组尾-1]（0 基、相对文本）。 }
  LOpen := -1;
  LN := 0;
  LI := 1;
  while LI <= System.Length(LText) do
  begin
    if LText[LI] = '[' then
      LOpen := LI
    else if (LText[LI] = ']') and (LOpen > 0) then
    begin
      if (LRel >= LOpen - 1) and (LRel <= LI - 1) then
      begin
        ALabel := System.Copy(LText, LOpen + 1, LI - LOpen - 1);
        Exit(LN);
      end;
      Inc(LN);
      LOpen := -1;
    end;
    Inc(LI);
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
  R: TuiScrollRegion;
  T: TRect;
  LTrack, LThumb: TStyle;
  TS, TSz, I: Integer;
begin
  if (not AGeom.NeedScroll) or (AGeom.ViewH <= 0) then
    Exit;
  T := ModalTrackRect(AGeom);
  R := ModalRegion(ATotal, AGeom.ViewH, AOffset);
  TS := ModalShared.ThumbStart(R, T.Height);
  TSz := ModalShared.ThumbSize(R, T.Height);
  LTrack := StyleFgBg(ATheme.Popup.Scrollbar, ATheme.Popup.Background);
  LThumb := StyleFgBg(ATheme.Popup.ScrollbarThumb, ATheme.Popup.Background);
  for I := 0 to T.Height - 1 do
    if (I >= TS) and (I < TS + TSz) then
      ABuf.SetString(T.X, T.Y + I, '█', LThumb)
    else
      ABuf.SetString(T.X, T.Y + I, '│', LTrack);
end;

procedure ModalRenderButtons(ABuf: TBuffer; const AGeom: TModalGeom;
  const ALabels: array of string; ASelected: Integer; const AScope: string;
  const ATheme: TTuiTheme);
var
  BS: TBorderSet;
  LBorder, LBg, LAct, LScopeSt: TStyle;
  I, N, X0, X1, SepY, ActY, BotY, Avail, Total, LX, LW: Integer;
  LText: string;
begin
  BS := BorderSetRounded;
  LBorder := StyleFgBg(ATheme.Popup.Border, ATheme.Popup.Background);
  LBg := StyleBg(ATheme.Popup.Background);
  LScopeSt := StyleFgBg(ATheme.Popup.ButtonNormal, ATheme.Popup.Background);
  X0 := AGeom.X;
  X1 := AGeom.X + AGeom.BoxW - 1;
  SepY := AGeom.Y + 3 + AGeom.ViewH;
  ActY := SepY + 1;
  if AScope <> '' then
    BotY := ActY + 2
  else
    BotY := ActY + 1;
  ABuf.SetString(X0, SepY, BS.LeftT, LBorder);
  for I := X0 + 1 to X1 - 1 do
    ABuf.SetString(I, SepY, BS.Horizontal, LBorder);
  ABuf.SetString(X1, SepY, BS.RightT, LBorder);
  { 按钮行 }
  ABuf.SetString(X0, ActY, BS.Vertical, LBorder);
  ABuf.FillRect(TRect.Make(X0 + 1, ActY, AGeom.BoxW - 2, 1), ' ', LBg);
  Avail := AGeom.BoxW - 2;
  N := System.Length(ALabels);
  Total := 0;
  for I := 0 to N - 1 do
    Total := Total + Integer(StringDisplayWidth(ALabels[I])) + 2;
  if N > 1 then
    Inc(Total, 2 * (N - 1));
  if Total > Avail then
    Total := Avail;
  LX := X0 + 1 + (Avail - Total) div 2;
  if LX < X0 + 1 then
    LX := X0 + 1;
  for I := 0 to N - 1 do
  begin
    LText := ' ' + ALabels[I] + ' ';
    LW := Integer(StringDisplayWidth(LText));
    if LX + LW > X1 then
      Break;
    if I = ASelected then
      LAct := StyleFgBg(ATheme.Popup.ButtonSelected, ATheme.Popup.Background)
    else
      LAct := StyleFgBg(ATheme.Popup.ButtonNormal, ATheme.Popup.Background);
    ABuf.SetString(LX, ActY, LText, LAct);
    Inc(LX, LW);
    if I < N - 1 then
      Inc(LX, 2);
  end;
  ABuf.SetString(X1, ActY, BS.Vertical, LBorder);
  if AScope <> '' then
  begin
    ABuf.SetString(X0, ActY + 1, BS.Vertical, LBorder);
    ABuf.FillRect(TRect.Make(X0 + 1, ActY + 1, AGeom.BoxW - 2, 1), ' ',
      LBg);
    ABuf.SetString(X0 + 2, ActY + 1,
      TruncateToWidth(AScope, AGeom.BoxW - 4), LScopeSt);
    ABuf.SetString(X1, ActY + 1, BS.Vertical, LBorder);
  end;
  ABuf.SetString(X0, BotY, BS.BottomLeft, LBorder);
  for I := X0 + 1 to X1 - 1 do
    ABuf.SetString(I, BotY, BS.Horizontal, LBorder);
  ABuf.SetString(X1, BotY, BS.BottomRight, LBorder);
end;

finalization
  GModalScroll.Free;
  GModalScroll := nil;

end.
