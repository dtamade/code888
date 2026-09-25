{ M13 modal 门测：可复用模态外壳（MODAL.md）——纯几何 + 拇指数学与 core
  同值（零自研断言）+ 自动隐藏 + 命中/拖拽映射 + 外框渲染（圆角/标题/[x]/
  动作）+ 轨 │ 拇指 █ 前景式；主区 x=118 ○/●/↑↓ 是轮次轨，不属本组件。 }
program test_modal;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.widget.scrollbar,
  code888.tui.theme,
  code888.tui.scroll,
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

var
  T: TTestSuite;
begin
  C := TuiScrollCtrl.Create;
  T := TTestSuite.Create('code888 tui modal (MODAL)');
  T.Test('geom center/bottom/cap', @TestGeomCenter);
  T.Test('geom no scroll reclaims', @TestGeomNoScroll);
  T.Test('geom empty', @TestGeomEmpty);
  T.Test('thumb math = core', @TestThumbEqualsCore);
  T.Test('clamp offset', @TestClamp);
  T.Test('hit zones', @TestHitZones);
  T.Test('hit hidden', @TestHitHidden);
  T.Test('render hidden', @TestRenderHidden);
  T.Test('render visible track+thumb', @TestRenderVisible);
  if not T.Run then
    Halt(1);
  C.Free;
end.
