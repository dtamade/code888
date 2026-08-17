{ 刀 21 门测：OSC 8 超链接检测器（code888.tui.link）——URL / 绝对路径 /
  ~ 路径 / root 相对路径（存在性 gate）→ span 收集 + cell 样式改写。
  注意检测器是纯函数：构造 buffer → TuiScanLinks → 断言 span + 样式。 }
program test_link;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  nextpas.core.tui.modifier,
  code888.tui.theme,
  code888.tui.link;

const
  LINKS_MAX = 32;

function MakeBuf(const ARow1: string): TBuffer;
begin
  Result := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 6), TCell(CELL_EMPTY));
  if ARow1 <> '' then
    Result.SetString(0, 0, ARow1, StyleDefault);
end;

{ span 是否覆盖列区间 [AColStart, AColEnd) }
function SpanCovers(const ASpan: TTuiLinkSpan; AColStart, AColEnd: Integer): Boolean;
begin
  Result := (Integer(ASpan.ColStart) = AColStart) and
            (Integer(ASpan.ColEnd) = AColEnd);
end;

function CellLinked(const B: TBuffer; AX, AY: Integer): Boolean;
var
  C: PCell;
begin
  C := B.CellAt(AX, AY);
  Result := (C <> nil) and (mbUnderlined in C^.Modifier);
end;

procedure TestUrlBasic;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('see https://example.com/x now');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '/home/u', L);
    CheckEqual(1, N, 'one url');
    CheckEqual('https://example.com/x', L[0].Url, 'url captured');
    CheckTrue(SpanCovers(L[0], 4, 25), 'url span cols (4..25)');
    CheckTrue(CellLinked(B, 4, 0), 'first char underlined');
    CheckTrue(CellLinked(B, 24, 0), 'last char underlined');
    CheckTrue(not CellLinked(B, 3, 0), 'prefix not linked');
    CheckTrue(not CellLinked(B, 25, 0), 'tail not linked');
  finally
    B.Free;
  end;
end;

procedure TestUrlTrailingPunct;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('go to https://example.com/x. then');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '', L);
    CheckEqual(1, N, 'one url');
    CheckEqual('https://example.com/x', L[0].Url, 'trailing dot stripped');
  finally
    B.Free;
  end;
end;

procedure TestUrlSuffixAndParenthesis;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('(see https://example.com/a,b) end');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '', L);
    CheckEqual(1, N, 'one url');
    CheckEqual('https://example.com/a,b', L[0].Url, 'comma kept, parens stripped');
  finally
    B.Free;
  end;
end;

procedure TestAbsPathExists;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  nextpas.core.fs.WriteFileText('/tmp/code888-link-abs.txt', 'x');
  B := MakeBuf('read /tmp/code888-link-abs.txt now');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '', L);
    CheckEqual(1, N, 'abs path linked');
    CheckEqual('file:///tmp/code888-link-abs.txt', L[0].Url, 'file url');
    CheckTrue(SpanCovers(L[0], 5, 30), 'abs path span');
    CheckTrue(CellLinked(B, 5, 0), 'abs path char linked');
  finally
    B.Free;
  end;
end;

procedure TestAbsPathMissingNotLinked;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('ghost /tmp/code888-link-ghost-does-not-exist.txt here');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '', L);
    CheckEqual(0, N, 'missing abs path not linked');
  finally
    B.Free;
  end;
end;

procedure TestHomePath;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
  LHome: string;
begin
  LHome := '/tmp/code888-link-home';
  try
    MkDir(LHome);
  except
    { 已存在/权限：写文件会再暴露真实问题 }
  end;
  nextpas.core.fs.WriteFileText('/tmp/code888-link-home/note.md', 'x');
  B := MakeBuf('see ~/note.md end');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', LHome, L);
    CheckEqual(1, N, 'home path linked');
    CheckEqual('file:///tmp/code888-link-home/note.md', L[0].Url, 'home expanded');
    { 无 home：不链接 }
    N := TuiScanLinks(B, Th, '/tmp', '', L);
    CheckEqual(0, N, 'no home -> ~ path not linked');
  finally
    B.Free;
  end;
end;

procedure TestRelPathRootExists;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  try
    MkDir('/tmp/code888-link-root');
  except
  end;
  try
    MkDir('/tmp/code888-link-root/src');
  except
  end;
  nextpas.core.fs.WriteFileText('/tmp/code888-link-root/src/app.ts', 'x');
  B := MakeBuf('edit src/app.ts now');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp/code888-link-root', '', L);
    CheckEqual(1, N, 'root relative linked');
    CheckEqual('file:///tmp/code888-link-root/src/app.ts', L[0].Url,
      'root joined + file url');
    { 无 root：不链接（无验证基准）}
    N := TuiScanLinks(B, Th, '', '', L);
    CheckEqual(0, N, 'no root -> rel not linked');
  finally
    B.Free;
  end;
end;

procedure TestRelPathWithoutDotExtNotLinked;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('think carefully and/or so');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '', L);
    CheckEqual(0, N, 'slashed prose not linked');
  finally
    B.Free;
  end;
end;

procedure TestSlashAbsDirNoExt;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('path /usr/bin/env ok');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '', '', L);
    CheckEqual(1, N, 'abs no-ext file linked (exists)');
    CheckEqual('file:///usr/bin/env', L[0].Url, 'file url');
  finally
    B.Free;
  end;
end;

procedure TestMultiLinksOneRow;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('a https://one.example b https://two.example c');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '', '', L);
    CheckEqual(2, N, 'two urls one row');
    CheckEqual('https://one.example', L[0].Url, 'first');
    CheckEqual('https://two.example', L[1].Url, 'second');
  finally
    B.Free;
  end;
end;

procedure TestWideGlyphColAlign;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  { 全角「测」占 2 列：'测测 ' = 列 0..4，URL 从列 5 开始 }
  B := MakeBuf('测测 https://example.com/x');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '', '', L);
    CheckEqual(1, N, 'url after wide glyphs');
    CheckTrue(SpanCovers(L[0], 5, 26), 'col aligned after wide glyphs');
  finally
    B.Free;
  end;
end;

procedure TestNoLinkText;
var
  B: TBuffer;
  Th: TTuiTheme;
  L: array[0..LINKS_MAX - 1] of TTuiLinkSpan;
  N: Integer;
begin
  B := MakeBuf('plain text with nothing special');
  Th := TuiThemeBuild(ttGrokNight);
  try
    N := TuiScanLinks(B, Th, '/tmp', '/home/u', L);
    CheckEqual(0, N, 'plain text no links');
  finally
    B.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 tui link (k21)');
  T.Test('url basic', @TestUrlBasic);
  T.Test('url trailing punct', @TestUrlTrailingPunct);
  T.Test('url suffix and parenthesis', @TestUrlSuffixAndParenthesis);
  T.Test('abs path exists', @TestAbsPathExists);
  T.Test('abs path missing not linked', @TestAbsPathMissingNotLinked);
  T.Test('home path', @TestHomePath);
  T.Test('rel path root exists', @TestRelPathRootExists);
  T.Test('slashed prose not linked', @TestRelPathWithoutDotExtNotLinked);
  T.Test('abs dir no ext', @TestSlashAbsDirNoExt);
  T.Test('multi links one row', @TestMultiLinksOneRow);
  T.Test('wide glyph col align', @TestWideGlyphColAlign);
  T.Test('no link text', @TestNoLinkText);
  if not T.Run then Halt(1);
end.