{ M13 S21 门测：统一滚动控制器（SCROLL.md §1/§4）——全部数学委托 core
  IScrollbar（零自研断言：与 core 同值即过）+ 自动隐藏 + 命中/拖拽映射 +
  分页钳制；session 集成断言见 test_session.lpr（滚轮/轨道点击/拖拽/隐藏）。 }
program test_scroll;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.widget.scrollbar,
  code888.tui.theme,
  code888.tui.scroll;

function Region(ATotal: Int64; AVisible: Integer; AOffset: Int64): TuiScrollRegion;
begin
  Result := Default(TuiScrollRegion);
  Result.Total := ATotal;
  Result.Visible := AVisible;
  Result.Offset := AOffset;
end;

var
  C: TuiScrollCtrl;

procedure TestShouldHide;
begin
  CheckTrue(C.ShouldHide(Region(10, 10, 0)), 'visible=total hide');
  CheckTrue(C.ShouldHide(Region(5, 10, 0)), 'visible>total hide');
  CheckTrue(not C.ShouldHide(Region(10, 9, 0)), 'overflow visible');
  CheckTrue(not C.ShouldHide(Region(100, 10, 0)), 'large overflow visible');
end;

procedure TestThumbMath;
begin
  { Total=100 / Visible=10 / track 20：thumb=2 行，offset 0 → start 0 }
  CheckEqual(2, C.ThumbSize(Region(100, 10, 0), 20), 'thumb size 2/20');
  CheckEqual(0, C.ThumbStart(Region(100, 10, 0), 20), 'thumb start 0');
  { offset 50：thumb start = 50/90*18 = 10 }
  CheckEqual(10, C.ThumbStart(Region(100, 10, 50), 20), 'thumb start mid');
  { Total=10/Visible=5：thumb=track/2，start 0 }
  CheckEqual(10, C.ThumbSize(Region(10, 5, 0), 20), 'thumb size half');
  { 极小 thumb 保底 1 }
  CheckEqual(1, C.ThumbSize(Region(1000, 1, 0), 20), 'thumb min 1');
end;

procedure TestHit;
var
  T: TRect;
begin
  T := TRect.Make(0, 0, 1, 20);
  { Total=100/V=10/offset 50：thumb=10..11 → above=9, thumb=10, below=12 }
  CheckTrue(C.Hit(Region(100, 10, 50), T, 2) = shAbove, 'hit above');
  CheckTrue(C.Hit(Region(100, 10, 50), T, 10) = shThumb, 'hit thumb');
  CheckTrue(C.Hit(Region(100, 10, 50), T, 15) = shBelow, 'hit below');
  CheckTrue(C.Hit(Region(100, 10, 50), T, 30) = shNone, 'hit outside');
end;

procedure TestDragMapping;
var
  T: TRect;
begin
  T := TRect.Make(0, 0, 1, 20);
  { Total=100/V=10：max offset=90；drag y=18 → 90（底部） }
  CheckEqual(90, C.OffsetFromDragY(Region(100, 10, 0), T, 18), 'drag bottom');
  { drag y=5 → 5/18*90 = 25 }
  CheckEqual(25, C.OffsetFromDragY(Region(100, 10, 0), T, 5), 'drag mid');
  { drag 超出轨道 → 钳制到底 }
  CheckEqual(90, C.OffsetFromDragY(Region(100, 10, 0), T, 99), 'drag overflow');
  { drag 在轨道上方 → 0 }
  CheckEqual(0, C.OffsetFromDragY(Region(100, 10, 0), T, -5), 'drag above');
  { 无可滚空间 → 0 }
  CheckEqual(0, C.OffsetFromDragY(Region(10, 10, 0), T, 10), 'drag no room');
end;

procedure TestPage;
begin
  { V=10：pageDown 步 10；pageUp 步 10（从 50） }
  CheckEqual(60, C.PageDown(Region(100, 10, 50)), 'page down 50+10');
  CheckEqual(40, C.PageUp(Region(100, 10, 50)), 'page up 50-10');
  { 顶部 pageUp 钳 0 }
  CheckEqual(0, C.PageUp(Region(100, 10, 0)), 'page up clamps 0');
  { 越界 pageDown 钳制由 clamped 收敛 }
  CheckEqual(90, C.Clamped(Region(100, 10, 999)), 'clamped max');
  CheckEqual(0, C.Clamped(Region(100, 10, -5)), 'clamped min');
end;

procedure TestRenderHidden;
var
  B: TBuffer;
  T: TRect;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 5), TCell(CELL_EMPTY));
  T := TRect.Make(9, 0, 1, 5);
  { 不可滚 → 不渲染（track 列保持空） }
  C.Render(B, T, Region(5, 5, 0), TuiThemeBuild(ttGrokNight));
  CheckTrue(Pos('█', B.RowAsString(0)) = 0, 'hidden renders nothing');
  { 可滚 → 槽位列有 thumb 字符 }
  C.Render(B, T, Region(50, 5, 0), TuiThemeBuild(ttGrokNight));
  CheckTrue(Pos('█', B.RowAsString(0)) > 0, 'track drawn');
  B.Free;
end;

{ T2 C4：主题必须显传——thumb 取给定主题的弹窗手柄色（非隐藏默认） }
procedure TestExplicitThemeHonored;
var
  B: TBuffer;
  T: TRect;
  Th: TTuiTheme;
  LTS: Integer;
begin
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 10, 5), TCell(CELL_EMPTY));
  T := TRect.Make(9, 0, 1, 5);
  Th := TuiThemeBuild(ttObsidian);
  C.Render(B, T, Region(50, 5, 0), Th);
  LTS := C.ThumbStart(Region(50, 5, 0), 5);
  CheckTrue((LTS >= 0) and (LTS < 5), 'thumb inside track');
  CheckTrue(ColorEquals(B.CellAt(9, LTS)^.Fg,
    ThemeStylePopupThumb(Th).Fg), 'thumb uses explicit theme');
  B.Free;
end;

var
  T: TTestSuite;
begin
  C := TuiScrollCtrl.Create;
  T := TTestSuite.Create('code888 tui scroll (M13 S21)');
  T.Test('should hide (S21)', @TestShouldHide);
  T.Test('thumb math (S21)', @TestThumbMath);
  T.Test('hit zones (S21)', @TestHit);
  T.Test('drag mapping (S21)', @TestDragMapping);
  T.Test('page/clamp (S21)', @TestPage);
  T.Test('render hidden (S21)', @TestRenderHidden);
  T.Test('explicit theme honored (T2 C4)', @TestExplicitThemeHonored);
  if not T.Run then
    Halt(1);
  C.Free;
end.
