{ L2 布局 rect 真帧探针：驱动 shipped 的 TuiLayoutTree（纯函数零 I/O），
  打印三列/主列/右栏 rect 行，供 PTY tmux harness 做 contains 断言。
  用法：layout_rect_probe <W> <H>；输出一行：
    layout-rect W=<W> H=<H> tree=<x,w> main=<x,w> side=<x,w> sb=<h> }
program layout_rect_probe;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.text.conv,
  code888.tui.layout;

var
  W, H: Integer;
  L: TTuiLayout;
begin
  if ParamCount < 2 then
  begin
    WriteLn('usage: layout_rect_probe <W> <H>');
    Halt(2);
  end;
  W := Integer(StrToIntDef(ParamStr(1), 0));
  H := Integer(StrToIntDef(ParamStr(2), 0));
  if (W <= 0) or (H <= 0) then
  begin
    WriteLn('layout_rect_probe: bad size');
    Halt(2);
  end;
  { 三列同开（SideWanted + TreeWanted）：与 test_layout TestBudgetAssemblyPin
    同一公开接口同一参数，pin 值同源。 }
  L := TuiLayoutTree(W, H, True, True);
  WriteLn('layout-rect W=' + IntToStr(W) + ' H=' + IntToStr(H) +
    ' tree=' + IntToStr(L.Tree.X) + ',' + IntToStr(L.Tree.Width) +
    ' main=' + IntToStr(L.Scrollback.X) + ',' + IntToStr(L.Scrollback.Width) +
    ' side=' + IntToStr(L.Side.X) + ',' + IntToStr(L.Side.Width) +
    ' sbh=' + IntToStr(L.Scrollback.Height));
end.
