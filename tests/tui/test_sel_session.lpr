program test_sel_session;

{ M13 S13b — 会话鼠标选择门测：状态机路由（连击/拖选）+ 复制文本 +
  wrap 映射 + 渲染反色。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  code888.session,
  code888.protocol,
  code888.tui.theme,
  code888.tui.scrollback,
  code888.tui.selection,
  code888.tui.render,
  code888.tui.app,
  code888.tui.session;

var
  T: TTestSuite;

function MakeSnap(const AText: string): TSessionSnapshot;
var
  S: TSessionSnapshot;
begin
  S := Default(TSessionSnapshot);
  SetLength(S.Messages, 1);
  S.Messages[0].Id := 'm1';
  S.Messages[0].Role := mrAssistant;
  SetLength(S.Messages[0].Parts, 1);
  S.Messages[0].Parts[0].Kind := pkText;
  S.Messages[0].Parts[0].Text := AText;
  Result := S;
end;

function MakeSession(const AText: string): TuiSession;
begin
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Result.SetSnapshot(MakeSnap(AText));
end;

{ 拖选：down(2,0) → drag(3,1) → up；选区文本跨行 }
procedure TestMouseDrag;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('ab cd'#10'ef gh');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 2, 0, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 3, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 1, 1020);
  CheckEqual(' cd'#10'ef g', Sess.SelectionText, 'drag across rows');
  { 释放后选区保留（渲染反色依赖）；再次单击新位置起新选 }
  Sess.ApplyMouse(mkDown, mbLeft, 0, 0, 2000);
  Sess.ApplyMouse(mkUp, mbLeft, 0, 0, 2010);
  CheckEqual('', Sess.SelectionText, 'single click empty selection');
  B.Free;
  Sess.Free;
end;

{ 双击选词（<500ms 同位连击）}
procedure TestDblClickWord;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('ab cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 0, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 0, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 0, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 3, 0, 1110);
  CheckEqual('cd', Sess.SelectionText, 'double click selects word');
  B.Free;
  Sess.Free;
end;

{ 三击选整行 }
procedure TestTripleClickLine;
var
  Sess: TuiSession;
  B: TBuffer;
begin
  Sess := MakeSession('ab cd'#10'ef');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 0, 1000);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 0, 1010);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 0, 1100);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 0, 1110);
  Sess.ApplyMouse(mkDown, mbLeft, 1, 0, 1200);
  Sess.ApplyMouse(mkUp, mbLeft, 1, 0, 1210);
  CheckEqual('ab cd', Sess.SelectionText, 'triple click selects line');
  B.Free;
  Sess.Free;
end;

{ wrap 段映射：窄视口下第二段列 = 段宽 + 渲染列 }
procedure TestWrapMapping;
var
  Sess: TuiSession;
  B: TBuffer;
  LLine, LCol: Integer;
begin
  Sess := MakeSession('abcdefghij klmnop');   { 16 列 → wrap 宽 10 → 段2: 'klmnop' }
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  { Render 内部按 buffer 宽设 wrap；映射测试需窄 wrap → 渲染后覆盖 }
  Sess.Model.SetWrapWidth(10);
  CheckTrue(Sess.Model.ViewRowToLogicalPos(0, 0, 2, LLine, LCol),
    'row0 maps');
  CheckEqual(0, LLine, 'row0 = logical line 0');
  CheckEqual(2, LCol, 'row0 col');
  CheckTrue(Sess.Model.ViewRowToLogicalPos(0, 1, 0, LLine, LCol),
    'row1 maps');
  CheckEqual(0, LLine, 'row1 = logical line 0 (wrap)');
  CheckEqual(10, LCol, 'row1 col = wrap offset + 0');
  { 跨 wrap 段拖选：段2 = ' klmnop'（列 10..16），列 12..15 = 'lmno' }
  Sess.ApplyMouse(mkDown, mbLeft, 2, 1, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 5, 1, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 5, 1, 1020);
  CheckEqual('lmno', Sess.SelectionText, 'selection on wrapped segment 2');
  B.Free;
  Sess.Free;
end;

{ 渲染反色：选中列 fg/bg 交换（bg = 原 fg） }
procedure TestRenderInvert;
var
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := MakeSession('ab cd');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  Sess.Render(B);
  Sess.ApplyMouse(mkDown, mbLeft, 3, 0, 1000);
  Sess.ApplyMouse(mkDrag, mbLeft, 4, 0, 1010);
  Sess.ApplyMouse(mkUp, mbLeft, 4, 0, 1020);
  Sess.Render(B);
  CheckTrue(ColorEquals(B.CellAt(4, 0)^.Bg, Th.Text),
    'selected cell bg = inverted fg');
  CheckTrue(not ColorEquals(B.CellAt(1, 0)^.Bg, Th.Text),
    'unselected cell bg untouched');
  B.Free;
  Sess.Free;
end;

begin
  T := TTestSuite.Create('tui sel session (M13 S13b)');
  T.Test('mouse drag select', @TestMouseDrag);
  T.Test('dbl click word', @TestDblClickWord);
  T.Test('triple click line', @TestTripleClickLine);
  T.Test('wrap segment mapping', @TestWrapMapping);
  T.Test('render inverted runs', @TestRenderInvert);

  if not T.Run then
    Halt(1);
end.
