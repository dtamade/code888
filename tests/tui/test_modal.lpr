{ M13 modal 门测：可复用模态外壳（MODAL.md）——纯几何 + 拇指数学与 core
  同值（零自研断言）+ 自动隐藏 + 命中/拖拽映射 + 外框渲染（圆角/标题/[x]/
  动作）+ 轨 │ 拇指 █ 前景式；主区 x=118 ○/●/↑↓ 是轮次轨，不属本组件。 }
program test_modal;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.tui.widget.scrollbar,
  code888.tui.theme,
  code888.tui.scroll,
  code888.tui.layout,
  code888.tui.complete,
  code888.tui.session.view.panel,
  code888.tui.session.view.geom,
  code888.tui.session.export,
  code888.tui.modal,
  code888.tui.editor.ai.review;  { R3：kEditorAiReviewFooter 单源 }

var
  C: TuiScrollCtrl;

function G(AScrollW, AMaxW, AMaxVis, AContentN: Integer): TModalGeom;
begin
  Result := ModalGeom(0, AScrollW, 24, 0, AMaxW, AMaxVis, AContentN);
end;

function R(ATotal: Int64; AVisible: Integer; AOffset: Int64): TuiScrollRegion;
begin
  Result.Total := ATotal;
  Result.Visible := AVisible;
  Result.Offset := AOffset;
end;

procedure TestGeomCenter;
var
  L: TModalGeom;
begin
  L := G(80, 56, 8, 10);
  CheckEqual(56, L.BoxW, 'boxw capped');
  CheckEqual(12, L.X, 'centered x');
  CheckEqual(8, L.ViewH, 'view capped');
  CheckEqual(14, L.BoxH, 'boxh = view+6');
  CheckEqual(9, L.Y, 'bottom anchored y');
  CheckTrue(L.NeedScroll, 'overflow needs scroll');
  CheckEqual(53, L.ContentW, 'content shrinks by track');
end;

procedure TestGeomNoScroll;
var
  L: TModalGeom;
begin
  L := G(80, 56, 8, 5);
  CheckEqual(5, L.ViewH, 'view = content');
  CheckEqual(11, L.BoxH, 'boxh = 5+6');
  CheckEqual(12, L.Y, 'bottom anchored y');
  CheckTrue(not L.NeedScroll, 'fits needs no scroll');
  CheckEqual(54, L.ContentW, 'slot reclaimed');
end;

procedure TestGeomEmpty;
var
  L: TModalGeom;
begin
  L := G(80, 56, 8, 0);
  CheckEqual(0, L.ViewH, 'empty view 0');
  CheckEqual(6, L.BoxH, 'chrome only');
  CheckTrue(not L.NeedScroll, 'empty needs no scroll');
end;

procedure TestThumbEqualsCore;
var
  B: IScrollbar;
begin
  B := TScrollbar.New.WithTotal(100).WithVisible(8).WithOffset(50);
  CheckEqual(B.ThumbStart(8), ModalThumbStart(100, 8, 8, 50), 'thumb start = core');
  CheckEqual(B.ThumbSize(8), ModalThumbSize(100, 8, 8), 'thumb size = core');
  CheckEqual(C.ThumbStart(R(100, 8, 50), 8),
    ModalThumbStart(100, 8, 8, 50), 'thumb start = controller');
end;

procedure TestClamp;
begin
  CheckEqual(0, ModalClampOffset(100, 8, -5), 'clamp min');
  CheckEqual(92, ModalClampOffset(100, 8, 999), 'clamp max');
  CheckEqual(50, ModalClampOffset(100, 8, 50), 'clamp mid');
  CheckEqual(0, ModalClampOffset(5, 8, 3), 'no room clamps 0');
end;

{ L3 窄扫回归：min_width 地板不得反撑爆窄终端（grok modal 0..70 全扫形态） }
procedure TestNarrowSweep;
var
  W: Integer;
  L: TModalGeom;
begin
  for W := 0 to 70 do
  begin
    L := ModalGeom(0, W, 24, 0, 56, 9, 10);
    CheckTrue(L.BoxW <= W, 'box never exceeds area at ' + IntToStr(W));
    CheckTrue(L.X >= 0, 'x non-negative at ' + IntToStr(W));
    CheckTrue(L.ContentW >= 0, 'content non-negative at ' + IntToStr(W));
    CheckTrue(L.Y >= 0, 'y non-negative at ' + IntToStr(W));
  end;
  L := ModalGeom(0, 10, 24, 0, 56, 9, 10);
  CheckEqual(10, L.BoxW, 'narrow floor clamps to area');
end;

procedure TestHitZones;
var
  L: TModalGeom;
  T: TRect;
begin
  L := G(80, 56, 8, 100);
  T := ModalTrackRect(L);
  CheckEqual(1, T.Width, 'track 1 col');
  CheckEqual(8, T.Height, 'track = viewh');
  CheckEqual(L.X + L.BoxW - 2, T.X, 'track inner right');
  { offset 50 → thumb start 3 size 1 }
  CheckTrue(ModalHit(L, 100, 8, 50, T.X, T.Y + 3) = shThumb, 'hit thumb');
  CheckTrue(ModalHit(L, 100, 8, 50, T.X, T.Y) = shAbove, 'hit above');
  CheckTrue(ModalHit(L, 100, 8, 50, T.X, T.Y + 7) = shBelow, 'hit below');
  CheckTrue(ModalHit(L, 100, 8, 50, T.X - 1, T.Y + 3) = shNone, 'miss outside');
end;

procedure TestHitHidden;
var
  L: TModalGeom;
begin
  L := G(80, 56, 8, 5);
  CheckEqual(0, ModalTrackRect(L).Width, 'hidden track empty');
  CheckTrue(ModalHit(L, 5, 5, 0, 40, 10) = shNone, 'hidden no hit');
end;

procedure TestRenderHidden;
var
  B: TBuffer;
  L: TModalGeom;
  I: Integer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 24), TCell(CELL_EMPTY));
  L := G(80, 56, 8, 5);
  ModalRenderBox(B, L, '模态窗体标题', TuiThemeBuild(ttTokyoNight));
  ModalRenderTrack(B, L, 5, 0, TuiThemeBuild(ttTokyoNight));
  ModalRenderFooter(B, L, '[Enter 确认] [Esc 取消]', True,
    TuiThemeBuild(ttTokyoNight));
  CheckTrue(Pos('╭', B.RowAsString(L.Y)) > 0, 'top-left corner');
  CheckTrue(Pos('╮', B.RowAsString(L.Y)) > 0, 'top-right corner');
  CheckTrue(Pos('[x]', B.RowAsString(L.Y + 1)) > 0, 'close box');
  CheckTrue(Pos('[Enter', B.RowAsString(L.Y + 3 + L.ViewH + 1)) > 0,
    'footer action');
  CheckTrue(Pos('╰', B.RowAsString(L.Y + 3 + L.ViewH + 2)) > 0,
    'bottom-left corner');
  for I := 0 to L.ViewH - 1 do
    CheckTrue(Pos('█', B.RowAsString(L.Y + 3 + I)) = 0,
      'hidden renders no thumb');
  B.Free;
end;

procedure TestRenderVisible;
var
  B: TBuffer;
  L: TModalGeom;
  T: TRect;
  TS: Integer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 24), TCell(CELL_EMPTY));
  L := G(80, 56, 8, 100);
  ModalRenderBox(B, L, '模态窗体标题', TuiThemeBuild(ttTokyoNight));
  ModalRenderTrack(B, L, 100, 50, TuiThemeBuild(ttTokyoNight));
  ModalRenderFooter(B, L, '[Enter 确认] [Esc 取消]', True,
    TuiThemeBuild(ttTokyoNight));
  T := ModalTrackRect(L);
  TS := ModalThumbStart(100, 8, 8, 50);
  CheckTrue(Pos('█', B.RowAsString(T.Y + TS)) > 0, 'thumb drawn');
  CheckTrue(Pos('█', B.RowAsString(T.Y)) = 0, 'above has no thumb');
  CheckTrue(Pos('│', B.RowAsString(T.Y)) > 0, 'track drawn above');
  CheckTrue(Pos('╰', B.RowAsString(L.Y + 3 + L.ViewH + 2)) > 0,
    'bottom border intact');
  B.Free;
end;

{ 弹出列表可见首项（t13f）：贴边、只滚一行、零边距、不居中。三仓同形——
  codex `scroll_state.rs:124-140` / opencode `autocomplete.tsx:541-551` /
  grok-build `file_search/state.rs:322-331`。
  回归锁的是**不变式**而不是某个硬编码值：选中项恒落在 [Top, Top+Visible)。
  实测的 bug 形状：64 候选 / 4 行可视，↓ 把 Sel 从 0 走到 10，原来渲染循环
  恒从第 0 项画 ⇒ 高亮出屏、滚动条钉在顶部。 }
procedure CheckListTopInvariants(ASel, AVisible, ATotal: Integer);
var
  Top: Integer;
begin
  Top := ModalListTop(ASel, AVisible, ATotal);
  if AVisible <= 0 then
  begin
    CheckEqual(0, Top, 'degenerate visible -> top 0');
    Exit;
  end;
  CheckTrue((Top >= 0) and (Top <= ATotal - AVisible),
    'top within [0, total-visible]');
  CheckTrue((Top <= ASel) and (ASel < Top + AVisible),
    'selected inside the window');
end;

procedure TestListTop;
var
  Top, I, J: Integer;
begin
  { 全量装得下 → 不滚 }
  CheckEqual(0, ModalListTop(0, 4, 3), 'fits: top 0');
  CheckEqual(0, ModalListTop(2, 4, 4), 'exact fit: top 0');
  { 回归形状：64 候选 / 4 行可视，Sel=10 → 贴边 Top=7 }
  CheckEqual(7, ModalListTop(10, 4, 64), 'sel 10 of 64/4 -> top 7');
  CheckEqual(0, ModalListTop(0, 4, 64), 'sel 0 -> top 0');
  CheckEqual(1, ModalListTop(4, 4, 64), 'sel 4 -> top 1 (one row)');
  { 到底：Top 上限 = total - visible }
  CheckEqual(60, ModalListTop(63, 4, 64), 'sel last -> top capped');
  { 往上走：贴顶，不越界 }
  CheckEqual(0, ModalListTop(2, 4, 64), 'small sel -> top 0');
  { 退化几何：0 可见 / 0 总量 }
  CheckEqual(0, ModalListTop(5, 0, 64), 'zero visible -> top 0');
  CheckEqual(0, ModalListTop(5, 4, 0), 'zero total -> top 0');
  CheckEqual(0, ModalListTop(0, 0, 0), 'all zero -> top 0');
  { 越界 Sel 双向夹紧（数据变了 Sel 可能悬空） }
  CheckEqual(60, ModalListTop(999, 4, 64), 'sel past end -> clamped');
  CheckEqual(0, ModalListTop(-5, 4, 64), 'negative sel -> clamped');
  { 扫描整片：任一 Sel 都不破不变式（比逐点断言更能挡住未来的改写） }
  for I := 0 to 63 do
    for J := 1 to 8 do
      CheckListTopInvariants(I, J, 64);
  { 可见高度大于总量：仍不滚 }
  CheckEqual(0, ModalListTop(2, 8, 5), 'visible > total -> top 0');
  CheckEqual(0, ModalListTop(4, 8, 5), 'visible > total, sel last -> top 0');
end;

{ 端到端：补全面板真的跟着选中项滚。纯函数 ModalListTop 绿不代表接线对了，
  这一条走真渲染面 SessionViewCompletionRender，断言「选中项那行真的在屏上、
  且它就是窗口的最后一行、窗口顶行是 Top 对应那条」。
  回归形状：CODE888_TUI_PICKER_COMPLETE_MAX=10 → 可视 4 行；64 候选、Sel=10
  → Top=7，画 cand7..cand10。原来渲染恒从第 0 项画，cand10 整条不在屏上。 }
procedure TestCompletionPanelScrolls;
var
  B: TBuffer;
  Lay: TTuiLayout;
  Box: TSessionCompletionBox;
  Th: TTuiTheme;
  FStyle: TStyle;
  I, R, X, Found: Integer;
  C: PCell;
  HasFocus: Boolean;
begin
  Th := TuiThemeBuild(ttTokyoNight);
  FStyle := ThemeStyleFocus(Th);
  Lay := Default(TTuiLayout);
  Lay.Scrollback := TRect.Make(0, 0, 100, 30);
  Box := Default(TSessionCompletionBox);
  Box.Open := True;
  SetLength(Box.Entries, 64);
  for I := 0 to 63 do
  begin
    Box.Entries[I].Text := 'cand' + IntToStr(I);
    Box.Entries[I].Detail := '';
  end;
  Box.Sel := 10;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  SessionViewCompletionRender(B, Lay, Box, Th);
  { 找「写着 cand10 且整行至少一格是焦点样式」的那一行 = 选中项行。
    不硬编面板内起始列——ModalGeom 会把框居中，列号由宽度算出来。 }
  Found := -1;
  for R := 0 to 29 do
    if Pos('cand10', B.RowAsString(R)) > 0 then
    begin
      HasFocus := False;
      for X := 0 to 99 do
      begin
        C := B.CellAt(X, R);
        if (C <> nil) and ColorEquals(C^.Fg, FStyle.Fg) and
           ColorEquals(C^.Bg, FStyle.Bg) then
        begin
          HasFocus := True;
          Break;
        end;
      end;
      if HasFocus then
        Found := R;
    end;
  CheckTrue(Found >= 0, 'sel=10 of 64: selected row painted in focus style');
  if Found >= 0 then
  begin
    CheckTrue(Pos('cand7', B.RowAsString(Found - 3)) > 0,
      'window top row is cand7 (top = 7)');
    CheckTrue(Pos('cand11', B.RowAsString(Found)) = 0,
      'nothing drawn past the selection');
    CheckTrue((Found - 4 < 0) or (Pos('cand6', B.RowAsString(Found - 4)) = 0),
      'cand6 scrolled off above');
  end;
  B.Free;
end;

procedure TestGeomShortScreen;
var
  L: TModalGeom;
begin
  { t13g：按可用高度钳制。ScrollY=10 / Bottom=23 ⇒ 可用 12；AMaxVis 9
    （+chrome 6 = 15）装不下 ⇒ 收到 ViewH=6，框不再下溢、动作行不被裁。 }
  L := ModalGeom(0, 80, 23, 10, 56, 9, 30);
  CheckEqual(6, L.ViewH, 'view clamped to available height');
  CheckEqual(12, L.BoxH, 'boxh = clamped view + chrome');
  CheckTrue(L.Y >= 10, 'box top within scrollback');
  CheckTrue(L.Y + L.BoxH - 1 <= 23, 'box bottom within scrollback');
  { 装得下时逐字节不变（t13f 的补全面板形状：ScrollY=0/Bottom=24） }
  L := ModalGeom(0, 80, 24, 0, 56, 8, 10);
  CheckEqual(8, L.ViewH, 'fits: view untouched');
  CheckEqual(14, L.BoxH, 'fits: boxh untouched');
  CheckEqual(9, L.Y, 'fits: y untouched');
  { 极端：可用高 < chrome ⇒ ViewH 归 0，不出负数、不崩 }
  L := ModalGeom(0, 80, 14, 10, 56, 9, 30);
  CheckTrue(L.ViewH >= 0, 'degenerate avail -> view >= 0');
  CheckEqual(6, L.BoxH, 'degenerate avail -> boxh = chrome only');
  { 内容为 0 不受高度钳制影响 }
  L := ModalGeom(0, 80, 23, 10, 56, 9, 0);
  CheckEqual(0, L.ViewH, 'empty content -> view 0');
end;

{ L3 单源等价：BoxWidthX(AMinW=0) == ModalGeom 宽与 X（0..70 全扫；
  deprecated 转发与单源逐字节一致，W=10 窄扫 pin 同 TestNarrowSweep）。 }
procedure TestBoxWidthXEqualsModalGeom;
var
  W: Integer;
  L: TTuiLayout;
  LG: TModalGeom;
  LBW, LX: Integer;
begin
  for W := 0 to 70 do
  begin
    L := TuiLayout(W, 24, False);
    BoxWidthX(L, 56, 0, LBW, LX);
    LG := ModalGeom(L.Scrollback.X, L.Scrollback.Width, L.Scrollback.Bottom,
      L.Scrollback.Y, 56, MaxInt, MaxInt);
    CheckEqual(LG.BoxW, LBW, 'boxw equals modal at ' + IntToStr(W));
    CheckEqual(LG.X, LX, 'x equals modal at ' + IntToStr(W));
  end;
  L := TuiLayout(10, 24, False);
  BoxWidthX(L, 56, 0, LBW, LX);
  CheckEqual(10, LBW, 'narrow floor clamps to area (not 20)');
end;

{ L3 export 几何 pin：RowsShown（payload 行数，存活）+ 旧 chrome=4 盒几何
  （deprecated，仅防误合并；ModalGeom chrome=6，两者差 2 不得等价替换）。 }
procedure TestExportGeomPinned;
var
  LBH, LY: Integer;
begin
  CheckEqual(1, SessionExportModalRowsShown(0, 9), 'empty keeps 1 placeholder');
  CheckEqual(5, SessionExportModalRowsShown(5, 9), '5 hits shown');
  CheckEqual(9, SessionExportModalRowsShown(99, 9), 'capped at 9');
  CheckEqual(9, SessionExportModalBoxH(5, 9), 'boxh = 4 + rows (chrome 4)');
  CheckEqual(24 - 9 - 1, SessionExportModalBottomY(24, 0, 9), 'bottom anchored');
  SessionExportModalGeom(24, 0, 5, 9, LBH, LY);
  CheckEqual(SessionExportModalBoxH(5, 9), LBH, 'geom = boxh');
  CheckEqual(SessionExportModalBottomY(24, 0, LBH), LY, 'geom = bottomY');
end;

{ R3：AI 补丁审阅面板的真实几何 + chrome 单源可见性。
  loop.EditorAiPatchRender 用 ModalGeom(0, W, H, 0, 56, 12, LN)，
  LN 上限 = kReviewMaxRows(400)。长补丁必须显示滚动轨，键位必须出现在
  页脚（旧版把键位塞 56 列标题会被裁）。这里用真 TBuffer cell 断言，
  不是 grep：证明这套几何下 Track/Footer 真的画得出来。 }
procedure TestReviewChromeR3;
var
  B: TBuffer;
  L: TModalGeom;
  Track: TRect;
  ThumbStart: Integer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 40), TCell(CELL_EMPTY));
  try
    L := ModalGeom(0, 80, 40, 0, 56, 12, 400);
    CheckTrue(L.NeedScroll, '400 review rows need scroll track');
    CheckTrue(L.ViewH > 0, 'review box has visible content rows');
    ModalRenderBox(B, L, ' 补丁审阅 · 2 hunk', TuiThemeBuild(ttTokyoNight));
    ModalRenderTrack(B, L, 400, 0, TuiThemeBuild(ttTokyoNight));
    ModalRenderFooter(B, L, kEditorAiReviewFooter, True,
      TuiThemeBuild(ttTokyoNight));
    Track := ModalTrackRect(L);
    ThumbStart := ModalThumbStart(400, L.ViewH, Track.Height, 0);
    CheckTrue(Pos('█', B.RowAsString(Track.Y + ThumbStart)) > 0,
      'review scroll thumb visible');
    CheckTrue(Pos('│', B.RowAsString(Track.Y + Track.Height - 1)) > 0,
      'review scroll track visible');
    CheckTrue(Pos('y=应用', B.RowAsString(L.Y + 3 + L.ViewH + 1)) > 0,
      'review footer shows apply key');
    CheckTrue(Pos('Esc=中止', B.RowAsString(L.Y + 3 + L.ViewH + 1)) > 0,
      'review footer shows abort key');
  finally
    B.Free;
  end;
end;

var
  T: TTestSuite;

begin
  C := TuiScrollCtrl.Create;
  T := TTestSuite.Create('code888 tui modal (MODAL)');
  T.Test('geom clamps to available height (t13g)', @TestGeomShortScreen);
  T.Test('list top edge-hug (t13f)', @TestListTop);
  T.Test('completion panel scrolls (t13f)', @TestCompletionPanelScrolls);
  T.Test('geom center/bottom/cap', @TestGeomCenter);
  T.Test('geom no scroll reclaims', @TestGeomNoScroll);
  T.Test('geom empty', @TestGeomEmpty);
  T.Test('thumb math = core', @TestThumbEqualsCore);
  T.Test('clamp offset', @TestClamp);
  T.Test('narrow sweep never exceeds area (L3)', @TestNarrowSweep);
  T.Test('boxwidthx equals modalgeom (L3)', @TestBoxWidthXEqualsModalGeom);
  T.Test('export geom pinned (L3)', @TestExportGeomPinned);
  T.Test('hit zones', @TestHitZones);
  T.Test('hit hidden', @TestHitHidden);
  T.Test('render hidden', @TestRenderHidden);
  T.Test('render visible track+thumb', @TestRenderVisible);
  T.Test('review chrome visible (R3)', @TestReviewChromeR3);
  if not T.Run then
    Halt(1);
  C.Free;
end.
