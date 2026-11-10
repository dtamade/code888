program test_lsp_hover;

{ T6.3 L3 — Hover / SignatureHelp 纯解析叶门测（`editor.lsp.hover`）。
  ① Hover 四形状：MarkupContent / MarkedString 串 / MarkedString 对象 /
     数组混合（段间空行、顺序保真）；
  ② Hover 归一：CRLF/CR→LF、markdown 反引号剥除、行尾空白裁掉、
     连续空行压缩、首尾空行裁掉；range 可选（有/无/半缺）；
  ③ Hover fail-soft：空串 / 非对象 / 坏 JSON / 无 contents / 空 value /
     顶层 error 形（不当内容渲染）；
  ④ Hover 行帽与单行帽（40 行 / 512 字符）+ Truncated 如实置位；
  ⑤ SignatureHelp：多签名、activeSignature 收口（越界/负数/缺省）、
     activeParameter 按当前签名参数数收口、参数 label 两形
     （字符串 / [start,end] UTF-16 偏移切片，含增补面字符）、
     documentation 两形（string / MarkupContent）、多签各参数独立；
  ⑥ SignatureHelp fail-soft：空串 / 非对象 / signatures 空或非数组 /
     顶层 error；ActiveSignature 便捷取值的边界。
  失败即 Halt(1)。零 IO/线程/进程。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp.hover;

{ ── ① Hover 四形状 ── }

procedure TestHoverShapes;
var
  H: TEditorLspHover;
begin
  { MarkupContent }
  CheckTrue(LspParseHover(
    '{"contents":{"kind":"plaintext","value":"hello"}}', H),
    'markupcontent parsed');
  CheckEqual(1, H.LineCount, 'markupcontent one line');
  CheckEqual('hello', H.Lines[0], 'markupcontent text');
  CheckFalse(H.HasRange, 'no range');

  { MarkedString 纯串 }
  CheckTrue(LspParseHover('{"contents":"plain"}', H), 'markedstring parsed');
  CheckEqual('plain', H.Lines[0], 'markedstring text');

  { MarkedString 对象（language+value）：只取 value，不渲染 language }
  CheckTrue(LspParseHover(
    '{"contents":{"language":"pascal","value":"x := 1;"}}', H),
    'markedstring object parsed');
  CheckEqual(1, H.LineCount, 'markedstring object one line');
  CheckEqual('x := 1;', H.Lines[0], 'markedstring object value only');

  { 数组混合：串 + 对象 + MarkupContent，段间补一空行 }
  CheckTrue(LspParseHover('{"contents":["a",{"language":"x","value":"b"},'
    + '{"kind":"markdown","value":"c"}]}', H), 'mixed array parsed');
  CheckEqual(5, H.LineCount, 'mixed array lines with separators');
  CheckEqual('a', H.Lines[0], 'array seg1');
  CheckEqual('', H.Lines[1], 'array sep1');
  CheckEqual('b', H.Lines[2], 'array seg2');
  CheckEqual('', H.Lines[3], 'array sep2');
  CheckEqual('c', H.Lines[4], 'array seg3');
end;

{ ── ② 归一与 range ── }

procedure TestHoverNormalize;
var
  H: TEditorLspHover;
begin
  { CRLF / CR 归一到 LF；markdown 反引号剥除；行尾空白裁掉 }
  CheckTrue(LspParseHover('{"contents":{"kind":"markdown","value":'
    + '"line1 `code`  \r\nline2\rline3"}}', H), 'normalize parsed');
  CheckEqual(3, H.LineCount, 'normalize three lines');
  CheckEqual('line1 code', H.Lines[0], 'backtick stripped + trailing ws cut');
  CheckEqual('line2', H.Lines[1], 'CR normalized');
  CheckEqual('line3', H.Lines[2], 'last line');

  { 连续空行压缩为一行；首尾空行裁掉 }
  CheckTrue(LspParseHover('{"contents":"\n\nA\n\n\n\nB\n\n"}', H),
    'blank compress parsed');
  CheckEqual(3, H.LineCount, 'blanks compressed to one');
  CheckEqual('A', H.Lines[0], 'leading blanks cut');
  CheckEqual('', H.Lines[1], 'single separator');
  CheckEqual('B', H.Lines[2], 'trailing blanks cut');

  { range 完整 }
  CheckTrue(LspParseHover('{"contents":"x","range":{"start":'
    + '{"line":3,"character":4},"end":{"line":5,"character":6}}}', H),
    'range parsed');
  CheckTrue(H.HasRange, 'range present');
  CheckEqual(3, H.StartLine, 'range start line');
  CheckEqual(4, H.StartCharacter, 'range start char');
  CheckEqual(5, H.EndLine, 'range end line');
  CheckEqual(6, H.EndCharacter, 'range end char');

  { range 半缺（只有 start）：HasRange=False，不半激活 }
  CheckTrue(LspParseHover('{"contents":"x","range":{"start":'
    + '{"line":1,"character":2}}}', H), 'half range still content');
  CheckFalse(H.HasRange, 'half range not activated');
end;

{ ── ③ Hover fail-soft ── }

procedure TestHoverFailSoft;
var
  H: TEditorLspHover;
begin
  CheckFalse(LspParseHover('', H), 'empty payload');
  CheckEqual(0, H.LineCount, 'empty payload zero lines');
  CheckFalse(LspParseHover('not-json', H), 'bad json');
  CheckFalse(LspParseHover('[]', H), 'array root rejected');
  CheckFalse(LspParseHover('{"contents":null}', H), 'null contents');
  CheckFalse(LspParseHover('{"contents":{"kind":"plaintext","value":""}}', H),
    'empty value rejected');
  CheckFalse(LspParseHover('{"contents":"   "}', H), 'whitespace-only rejected');
  CheckTrue(H.LineCount = 0, 'no residual lines after failure');
  { 顶层 error 形不当内容渲染（L1 已归 eloError，本层再防一次） }
  CheckFalse(LspParseHover(
    '{"error":{"code":-32601,"message":"Method not found"}}', H),
    'error payload not rendered as hover');
  CheckFalse(EditorLspHoverVisible(H), 'invisible after failure');
end;

{ ── ④ 行帽 / 单行帽 ── }

procedure TestHoverCaps;
var
  H: TEditorLspHover;
  LJson, LLong: string;
  LI: Integer;
begin
  { 60 行 → 截到 40 行并置 Truncated }
  LJson := '{"contents":"';
  for LI := 1 to 60 do
  begin
    if LI > 1 then
      LJson := LJson + '\n';
    LJson := LJson + 'L' + IntToStr(LI);
  end;
  LJson := LJson + '"}';
  CheckTrue(LspParseHover(LJson, H), 'capped lines parsed');
  CheckEqual(kEditorLspHoverMaxLines, H.LineCount, 'lines capped');
  CheckTrue(H.Truncated, 'lines truncation flagged');
  CheckEqual('L1', H.Lines[0], 'first line kept');

  { 单行超长 → 截到 512 字符并置 Truncated }
  SetLength(LLong, kEditorLspHoverMaxLineChars + 100);
  for LI := 1 to Length(LLong) do
    LLong[LI] := 'z';
  CheckTrue(LspParseHover('{"contents":"' + LLong + '"}', H),
    'long line parsed');
  CheckEqual(1, H.LineCount, 'long line one row');
  CheckEqual(kEditorLspHoverMaxLineChars, Length(H.Lines[0]),
    'long line char capped');
  CheckTrue(H.Truncated, 'line truncation flagged');
end;

{ ── ⑤ SignatureHelp 正常路径 ── }

procedure TestSignatureHelp;
var
  S: TEditorLspSignatureHelp;
  Sig: TEditorLspSignature;
begin
  CheckTrue(LspParseSignatureHelp('{"signatures":['
    + '{"label":"f(a, b)","documentation":"first",'
    + '"parameters":[{"label":"a"},{"label":"b"}]},'
    + '{"label":"g(x)","parameters":[{"label":"x"}],"documentation":'
    + '{"kind":"markdown","value":"second"}}],'
    + '"activeSignature":1,"activeParameter":0}', S), 'signature parsed');
  CheckEqual(2, S.Count, 'two signatures');
  CheckEqual(1, S.ActiveSignature, 'active signature honored');
  CheckEqual(0, S.ActiveParameter, 'active parameter honored');
  CheckEqual('f(a, b)', S.Signatures[0].LabelText, 'sig0 label');
  CheckEqual('first', S.Signatures[0].Documentation, 'sig0 doc string');
  CheckEqual(2, Length(S.Signatures[0].Parameters), 'sig0 param count');
  CheckEqual('a', S.Signatures[0].Parameters[0].LabelText, 'sig0 p0 label');
  CheckEqual('g(x)', S.Signatures[1].LabelText, 'sig1 label');
  CheckEqual('second', S.Signatures[1].Documentation, 'sig1 doc markup');
  CheckEqual(1, Length(S.Signatures[1].Parameters), 'sig1 param count');

  Sig := EditorLspActiveSignature(S);
  CheckEqual('g(x)', Sig.LabelText, 'active signature accessor');
  CheckTrue(EditorLspSignatureVisible(S), 'signature visible');

  { activeSignature 越界 → 收口到末位；activeParameter 越界 → 收口 }
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"a",'
    + '"parameters":[{"label":"p0"}]},{"label":"b",'
    + '"parameters":[{"label":"q0"},{"label":"q1"}]}],'
    + '"activeSignature":99,"activeParameter":99}', S), 'clamp parsed');
  CheckEqual(1, S.ActiveSignature, 'active signature clamped');
  CheckEqual(1, S.ActiveParameter, 'active parameter clamped to sig1 count');

  { 审计 L0#8：activeSignature/activeParameter 是 LSP uinteger（JSON 可给
    Int64）；Integer(AsInt) 回绕会让 2^32 变 0、2^31 变负极大值，钳制
    后可能选错签名。必须饱和收口到 [0, Count-1] / 参数末位。 }
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"a",'
    + '"parameters":[{"label":"p0"}]},{"label":"b",'
    + '"parameters":[{"label":"q0"},{"label":"q1"}]}],'
    + '"activeSignature":4294967296,"activeParameter":4294967296}', S),
    'huge active indices parsed');
  CheckEqual(1, S.ActiveSignature, 'huge active signature clamps to last');
  CheckEqual(1, S.ActiveParameter, 'huge active parameter clamps to last');
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"a",'
    + '"parameters":[{"label":"p0"}]},{"label":"b",'
    + '"parameters":[{"label":"q0"}]}],'
    + '"activeSignature":2147483648,"activeParameter":2147483648}', S),
    'int32 wrap active indices parsed');
  CheckEqual(1, S.ActiveSignature, 'wrapped active signature clamps to last');
  CheckEqual(0, S.ActiveParameter, 'wrapped active parameter clamps to last');

  { 缺省 activeSignature/activeParameter }
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"only"}]}', S),
    'defaults parsed');
  CheckEqual(0, S.ActiveSignature, 'default active signature 0');
  CheckEqual(-1, S.ActiveParameter, 'default active parameter -1 (no params)');

  { 参数 label 数组形：按签名 label 的 UTF-16 偏移切片 }
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"do(a, b)",'
    + '"parameters":[{"label":[3,4]},{"label":[6,7]}]}]}', S),
    'param offset labels parsed');
  CheckEqual('a', S.Signatures[0].Parameters[0].LabelText,
    'offset label sliced a');
  CheckEqual('b', S.Signatures[0].Parameters[1].LabelText,
    'offset label sliced b');

  { 增补面字符（U+1F600 = 4 字节 UTF-8 = 2 UTF-16 码元）偏移正确 }
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"f(😀, y)",'
    + '"parameters":[{"label":[1,1]}]}]}', S), 'surrogate label parsed');
  { label 的 UTF-16 布局：f=0,(=1,😀=2..3,,=4,space=5,y=6,)=7
    取 [1,4) = "(😀" }
  CheckTrue(LspParseSignatureHelp('{"signatures":[{"label":"f(😀, y)",'
    + '"parameters":[{"label":[2,4]}]}]}', S), 'surrogate range parsed');
  CheckEqual('😀', S.Signatures[0].Parameters[0].LabelText,
    'surrogate sliced by code units');
end;

{ ── ⑥ SignatureHelp fail-soft ── }

procedure TestSignatureFailSoft;
var
  S: TEditorLspSignatureHelp;
  Sig: TEditorLspSignature;
begin
  CheckFalse(LspParseSignatureHelp('', S), 'empty payload');
  CheckEqual(0, S.Count, 'empty no signatures');
  CheckFalse(LspParseSignatureHelp('nope', S), 'bad json');
  CheckFalse(LspParseSignatureHelp('{"signatures":[]}', S), 'empty array');
  CheckFalse(LspParseSignatureHelp('{"signatures":"x"}', S), 'non-array');
  CheckFalse(LspParseSignatureHelp('{}', S), 'missing signatures');
  CheckFalse(LspParseSignatureHelp(
    '{"error":{"code":-32601,"message":"nope"}}', S), 'error payload');
  CheckFalse(EditorLspSignatureVisible(S), 'invisible after failure');
  Sig := EditorLspActiveSignature(S);
  CheckEqual('', Sig.LabelText, 'active accessor safe when empty');
  CheckEqual(0, Length(Sig.Parameters), 'active accessor no params');
end;

{ R2 复审：大数组逐项保真（把「为提速而丢项/错序/截参数」挡在门外）。
  LspParseSignatureHelp / LspParseHover 的旧 ArrayGet(I) 索引循环 O(n^2)；
  改 ArrayFirst/ArrayNext 游标后必须逐项语义不变。 }
procedure TestLargeArrayLosslessR2;
const
  kN = 300;
var
  LJson: string;
  LI, LJ: Integer;
  S: TEditorLspSignatureHelp;
  H: TEditorLspHover;
begin
  LJson := '{"signatures":[';
  for LI := 0 to kN - 1 do
  begin
    if LI > 0 then
      LJson := LJson + ',';
    LJson := LJson + '{"label":"fn' + IntToStr(LI) + '","parameters":[';
    for LJ := 0 to 2 do
    begin
      if LJ > 0 then
        LJson := LJson + ',';
      LJson := LJson + '{"label":"p' + IntToStr(LI) + '_' +
        IntToStr(LJ) + '"}';
    end;
    LJson := LJson + ']}';
  end;
  LJson := LJson + '],"activeSignature":0}';
  CheckTrue(LspParseSignatureHelp(LJson, S), 'large signature array parsed');
  CheckEqual(kN, S.Count, 'all signatures kept');
  CheckEqual('fn0', S.Signatures[0].LabelText, 'first signature label');
  CheckEqual('fn' + IntToStr(kN - 1), S.Signatures[kN - 1].LabelText,
    'last signature label (order preserved)');
  CheckEqual(3, Length(S.Signatures[kN - 1].Parameters),
    'last signature params kept');
  CheckEqual('p' + IntToStr(kN - 1) + '_2',
    S.Signatures[kN - 1].Parameters[2].LabelText, 'last param label exact');

  { hover contents 数组：行帽 40，逐段读取仍须保真前 40 行 + Truncated }
  LJson := '{"contents":[';
  for LI := 0 to kN - 1 do
  begin
    if LI > 0 then
      LJson := LJson + ',';
    LJson := LJson + '"seg' + IntToStr(LI) + '"';
  end;
  LJson := LJson + ']}';
  CheckTrue(LspParseHover(LJson, H), 'large contents array parsed');
  CheckEqual(kEditorLspHoverMaxLines, H.LineCount, 'hover lines capped');
  CheckEqual('seg0', H.Lines[0], 'first hover line kept');
  CheckTrue(H.Truncated, 'hover truncation flagged');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('editor.lsp.hover');
  T.Test('hover shapes (T6.3 L3)', @TestHoverShapes);
  T.Test('hover normalize + range (T6.3 L3)', @TestHoverNormalize);
  T.Test('hover fail-soft (T6.3 L3)', @TestHoverFailSoft);
  T.Test('hover caps (T6.3 L3)', @TestHoverCaps);
  T.Test('signature help (T6.3 L3)', @TestSignatureHelp);
  T.Test('signature fail-soft (T6.3 L3)', @TestSignatureFailSoft);
  T.Test('large array lossless (R2 复审)', @TestLargeArrayLosslessR2);
  if not T.Run then
    Halt(1);
end.
