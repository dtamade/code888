program test_lsp_info;

{ T6.3 L3 — hover/signature 浮层绘制叶门测（`session.view.lspinfo`）。
  ① hover 几何：优先上方 / 上方不足下移 / 两侧都不足取大侧并钳制 /
     水平越界回钳 / 宽超限钳到 72 与可用区；
  ② signature 几何：优先下方 / 下方不足上移；
  ③ 可用区过小/无内容 → Placed=False（不画，不越界）；
  ④ 内容宽算术：最长行 + 2、帽、可用区钳制、空行兜底；
  ⑤ hover 真绘制：外框/标题/内容行落在期望行，内容不进 chrome 行，
     矩形与几何一致，`(截断)` 标题如实；
  ⑥ signature 真绘制：多签签名行、当前签选中、参数行 `> `、`(+N)` 提示、
     标题含 `n/N`。
  失败即 Halt(1)。零 IO/线程/进程（真 TBuffer，不碰终端）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  code888.tui.theme,
  code888.tui.editor.lsp.hover,
  code888.tui.session.view.lspinfo;

const
  { 120x40 编辑面（典型 80x24 之上留足空间，便于断言"上方/下方"）。 }
  kAreaX = 0;
  kAreaY = 0;
  kAreaW = 120;
  kAreaH = 40;

function Area: TRect;
begin
  Result := TRect.Make(kAreaX, kAreaY, kAreaW, kAreaH);
end;

function BufRow(const Buf: TBuffer; AY: Integer; AFrom, ALen: Integer): string;
var
  LI: Integer;
  C: PCell;
begin
  Result := '';
  for LI := AFrom to AFrom + ALen - 1 do
  begin
    C := Buf.CellAt(LI, AY);
    if C = nil then
      Result := Result + ' '
    else
      Result := Result + CellGlyphAsString(C^);
  end;
end;

{ 宽字符（CJK）占两格，第二格是 Skip 标记、CellGlyphAsString 返回空格；
  断言中文标题/内容前先把这个占位空格压掉（否则 `截断` 变成 `截 断`）。 }
function SqueezeWide(const S: string): string;
var
  LI: Integer;
begin
  Result := '';
  LI := 1;
  while LI <= System.Length(S) do
  begin
    { ASCII 空格紧跟非 ASCII 时视为占位：只在「空格 + 多字节」处压缩。 }
    if (S[LI] = ' ') and (LI < System.Length(S)) and (Ord(S[LI + 1]) >= $80) then
      Inc(LI)                            { 丢占位空格 }
    else
    begin
      Result := Result + S[LI];
      Inc(LI);
    end;
  end;
end;

{ ── ① hover 几何 ── }

procedure TestHoverPlacement;
var
  R: TLspInfoRect;
begin
  { 锚点在中间（y=20），内容 5 行 → 高 5+4=9。上方放得下 → lipAbove。 }
  R := LspInfoPlaceHover(Area, 10, 20, 30, 5);
  CheckTrue(R.Placed, 'hover placed');
  CheckTrue(R.Placement = lipAbove, 'hover prefers above');
  CheckEqual(20 - R.H, R.Y, 'hover above bottom touches anchor');

  { 锚点贴顶（y=1）→ 上方放不下 → lipBelow }
  R := LspInfoPlaceHover(Area, 10, 1, 30, 5);
  CheckTrue(R.Placed, 'top anchor placed');
  CheckTrue(R.Placement = lipBelow, 'top anchor flips below');
  CheckEqual(2, R.Y, 'below starts at anchor+1');

  { 锚点贴底（y=39）→ 上方放得下 → lipAbove }
  R := LspInfoPlaceHover(Area, 10, 39, 30, 5);
  CheckTrue(R.Placement = lipAbove, 'bottom anchor stays above');

  { 内容高几乎占满可用区（40-4=36 行），上方下方都放不下 →
     取空间大的一侧并钳制在可用区内 }
  R := LspInfoPlaceHover(Area, 10, 20, 30, 36);
  CheckTrue(R.Placed, 'tall content placed');
  CheckTrue(R.Y >= kAreaY, 'tall content top in area');
  CheckTrue(R.Y + R.H <= kAreaY + kAreaH, 'tall content bottom in area');

  { 水平：锚点靠右（x=110），宽 30 → 右越界 → 左移 }
  R := LspInfoPlaceHover(Area, 110, 20, 28, 3);
  CheckTrue(R.X + R.W <= kAreaX + kAreaW, 'right edge clamped');
  CheckTrue(R.X >= kAreaX, 'left edge not negative');
end;

{ ── ② signature 几何 ── }

procedure TestSignaturePlacement;
var
  R: TLspInfoRect;
begin
  { 默认下方 }
  R := LspInfoPlaceSignature(Area, 10, 20, 30, 3);
  CheckTrue(R.Placed, 'signature placed');
  CheckTrue(R.Placement = lipBelow, 'signature prefers below');
  CheckEqual(21, R.Y, 'signature below starts at anchor+1');

  { 下方不足（锚点贴底）→ 上移 }
  R := LspInfoPlaceSignature(Area, 10, 36, 30, 3);
  CheckTrue(R.Placed, 'bottom signature placed');
  CheckTrue(R.Placement = lipAbove, 'bottom signature flips above');
  CheckTrue(R.Y + R.H <= kAreaY + kAreaH, 'above signature in area');
end;

{ ── ③ 过小可用区 / 无内容 ── }

procedure TestDegenerate;
var
  R: TLspInfoRect;
  H: TEditorLspHover;
  S: TEditorLspSignatureHelp;
  Buf: TBuffer;
  LTheme: TTuiTheme;
begin
  { 无内容（解析层判定不可见） }
  R := LspInfoPlaceHover(Area, 10, 20, 0, 0);
  CheckFalse(R.Placed, 'zero content not placed');

  { 窄区（< 8 列）真绘制不画 }
  LTheme := TuiThemeBuild(ttGrokNight);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, kAreaW, kAreaH), CELL_EMPTY);
  try
    H := Default(TEditorLspHover);
    H.Lines := nil;
    SetLength(H.Lines, 1);
    H.Lines[0] := 'x';
    H.LineCount := 1;
    R := SessionViewLspHoverRender(Buf, TRect.Make(0, 0, 5, 30), 1, 1, H,
      'h', LTheme);
    CheckFalse(R.Placed, 'narrow area no-op');
    { 空内容真绘制不画 }
    H.LineCount := 0;
    R := SessionViewLspHoverRender(Buf, Area, 1, 1, H, 'h', LTheme);
    CheckFalse(R.Placed, 'invisible hover no-op');
    S := Default(TEditorLspSignatureHelp);
    R := SessionViewLspSignatureRender(Buf, Area, 1, 1, S, LTheme);
    CheckFalse(R.Placed, 'invisible signature no-op');
  finally
    Buf.Free;
  end;
end;

{ ── ④ 内容宽算术 ── }

procedure TestContentWidth;
var
  L: TStringArray;
begin
  SetLength(L, 2);
  L[0] := 'abc';
  L[1] := 'abcdefg';
  CheckEqual(9, LspInfoContentWidth(L, kAreaW), 'width = longest + 2');

  L[0] := '';
  L[1] := '';
  CheckEqual(8, LspInfoContentWidth(L, kAreaW), 'empty lines min width 8');

  L[0] := 'abcdefghij';
  CheckEqual(12, LspInfoContentWidth(L, 20), 'area clamp');

  SetLength(L[0], 200);
  FillChar(L[0][1], 200, 'z');
  CheckEqual(kLspInfoMaxWidth, LspInfoContentWidth(L, kAreaW), 'max width cap');
end;

{ ── ⑤ hover 真绘制 ── }

procedure TestHoverRender;
var
  H: TEditorLspHover;
  Buf: TBuffer;
  LTheme: TTuiTheme;
  R: TLspInfoRect;
  LRowText: string;
  LI: Integer;
begin
  LTheme := TuiThemeBuild(ttGrokNight);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, kAreaW, kAreaH), CELL_EMPTY);
  try
    H := Default(TEditorLspHover);
    SetLength(H.Lines, 3);
    H.Lines[0] := 'alpha';
    H.Lines[1] := 'beta';
    H.Lines[2] := 'gamma';
    H.LineCount := 3;
    H.Truncated := True;

    R := SessionViewLspHoverRender(Buf, Area, 10, 20, H, 'sym', LTheme);
    CheckTrue(R.Placed, 'hover rendered');
    CheckTrue(R.Placement = lipAbove, 'hover above when room');

    { 标题行（Y+1）从 X+2 起，宽 = BoxW-7（TitleMax）；含符号与截断标记 }
    LRowText := SqueezeWide(BufRow(Buf, R.Y + 1, R.X + 2, R.W - 7));
    CheckTrue(Pos('sym', LRowText) > 0, 'title contains symbol: ' + LRowText);
    CheckTrue(Pos('截断', LRowText) > 0, 'truncation flagged in title');

    { 内容行从 Y+3 起，逐行落位 }
    LRowText := BufRow(Buf, R.Y + 3, R.X + 1, R.W - 2);
    CheckTrue(Pos('alpha', LRowText) > 0, 'content line 0: ' + LRowText);
    LRowText := BufRow(Buf, R.Y + 4, R.X + 1, R.W - 2);
    CheckTrue(Pos('beta', LRowText) > 0, 'content line 1');
    LRowText := BufRow(Buf, R.Y + 5, R.X + 1, R.W - 2);
    CheckTrue(Pos('gamma', LRowText) > 0, 'content line 2');

    { 内容不进 chrome：标题区不含内容首行 }
    LRowText := BufRow(Buf, R.Y + 1, R.X + 2, R.W - 7);
    CheckTrue(Pos('alpha', LRowText) = 0, 'content not in title row');

    { 矩形高 = 3 内容 + 4 chrome = 7 }
    CheckEqual(7, R.H, 'hover height = content + chrome');
    CheckTrue(R.Y + R.H <= kAreaY + kAreaH, 'hover in area');
  finally
    Buf.Free;
  end;
end;

{ ── ⑥ signature 真绘制 ── }

procedure TestSignatureRender;
var
  S: TEditorLspSignatureHelp;
  Buf: TBuffer;
  LTheme: TTuiTheme;
  R: TLspInfoRect;
  LRowText: string;
begin
  LTheme := TuiThemeBuild(ttGrokNight);
  Buf := TBuffer.CreateFilled(TRect.Make(0, 0, kAreaW, kAreaH), CELL_EMPTY);
  try
    S := Default(TEditorLspSignatureHelp);
    SetLength(S.Signatures, 2);
    S.Signatures[0].LabelText := 'f(a, b)';
    SetLength(S.Signatures[0].Parameters, 2);
    S.Signatures[0].Parameters[0].LabelText := 'a';
    S.Signatures[0].Parameters[1].LabelText := 'b';
    S.Signatures[1].LabelText := 'g(x)';
    SetLength(S.Signatures[1].Parameters, 1);
    S.Signatures[1].Parameters[0].LabelText := 'x';
    S.Count := 2;
    S.ActiveSignature := 0;
    S.ActiveParameter := 1;

    R := SessionViewLspSignatureRender(Buf, Area, 10, 20, S, LTheme);
    CheckTrue(R.Placed, 'signature rendered');
    CheckTrue(R.Placement = lipBelow, 'signature below');

    LRowText := BufRow(Buf, R.Y + 1, R.X + 2, R.W - 7);
    CheckTrue(Pos('1/2', LRowText) > 0, 'title has n/N: ' + LRowText);

    { 第 0 内容行 = 签名 0 }
    LRowText := BufRow(Buf, R.Y + 3, R.X + 1, R.W - 2);
    CheckTrue(Pos('f(a, b)', LRowText) > 0, 'sig0 label drawn: ' + LRowText);
    { 第 1 内容行 = 当前参数（activeParameter=1 → b） }
    LRowText := BufRow(Buf, R.Y + 4, R.X + 1, R.W - 2);
    CheckTrue(Pos('b', LRowText) > 0, 'active param drawn: ' + LRowText);
    CheckTrue(Pos('> ', LRowText) > 0, 'active param marker');
    { 第 2 内容行 = 签名 1 }
    LRowText := BufRow(Buf, R.Y + 5, R.X + 1, R.W - 2);
    CheckTrue(Pos('g(x)', LRowText) > 0, 'sig1 label drawn: ' + LRowText);
    CheckTrue(R.Y + R.H <= kAreaY + kAreaH, 'signature in area');
  finally
    Buf.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('session.view.lspinfo');
  T.Test('hover placement (T6.3 L3)', @TestHoverPlacement);
  T.Test('signature placement (T6.3 L3)', @TestSignaturePlacement);
  T.Test('degenerate no-op (T6.3 L3)', @TestDegenerate);
  T.Test('content width (T6.3 L3)', @TestContentWidth);
  T.Test('hover render (T6.3 L3)', @TestHoverRender);
  T.Test('signature render (T6.3 L3)', @TestSignatureRender);
  if not T.Run then
    Halt(1);
end.
