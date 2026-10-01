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
  code888.tui.modal;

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

{ G12 模态键路零分配：Modal* 五函数复用单例，直驱真实函数 200 轮，
  暖机后控制器创建数零增长（旧实现每调用一次 Create 一次，此处红）。 }
procedure TestModalKeyRoadZeroAlloc;
var
  I: Integer;
  Start, After: Integer;
  L: TModalGeom;
  T: TRect;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttTokyoNight);
  L := G(80, 56, 8, 100);
  T := ModalTrackRect(L);
  { 暖机：单例在此建成 }
  ModalClampOffset(100, 8, 50);
  ModalThumbStart(100, 8, 8, 50);
  ModalThumbSize(100, 8, 8);
  ModalHit(L, 100, 8, 50, T.X, T.Y + 3);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 24), TCell(CELL_EMPTY));
  try
    ModalRenderTrack(B, L, 100, 50, Th);
  finally
    B.Free;
  end;
  Start := TuiScrollCtrlCreationsForTest;
  for I := 1 to 200 do
  begin
    CheckEqual(Int64(50), ModalClampOffset(100, 8, 50), 'clamp stable under reuse');
    CheckEqual(ModalThumbStart(100, 8, 8, 50), ModalThumbStart(100, 8, 8, 50), 'thumb start stable');
    CheckEqual(ModalThumbSize(100, 8, 8), ModalThumbSize(100, 8, 8), 'thumb size stable');
    CheckTrue(ModalHit(L, 100, 8, 50, T.X, T.Y + 3) = shThumb, 'hit stable');
  end;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 80, 24), TCell(CELL_EMPTY));
  try
    for I := 1 to 50 do
      ModalRenderTrack(B, L, 100, 50, Th);
  finally
    B.Free;
  end;
  After := TuiScrollCtrlCreationsForTest;
  CheckEqual(Int64(Start), Int64(After), 'modal key road zero new controllers');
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
  T.Test('modal key road zero alloc (G12)', @TestModalKeyRoadZeroAlloc);
  T.Test('hit zones', @TestHitZones);
  T.Test('hit hidden', @TestHitHidden);
  T.Test('render hidden', @TestRenderHidden);
  T.Test('render visible track+thumb', @TestRenderVisible);
  if not T.Run then
    Halt(1);
  C.Free;
end.
