program test_lsp_semantics;

{**
 * T6.4 L0 — editor.lsp.semantics 纯叶门测（零 IO/线程/进程）。
 *
 * 8 腿：legend 映射 / full 解码（5 元组 + 跨行 delta）/ resultId /
 * delta edits 两形（补丁 + 全量当 delta）/ 行视图覆盖 / inlay 两形 /
 * 畸形与帽 / 帧值语义（关闭零开销 = 纯函数不自行请求）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.tui.syntax,
  code888.tui.editor.lsp.semantics;

function Legend: TStringArray;
begin
  Result := nil;
  System.SetLength(Result, 5);
  Result[0] := 'keyword'; Result[1] := 'type'; Result[2] := 'string';
  Result[3] := 'variable'; Result[4] := 'number';
end;

{ UTF-16 列 → 字节（测试里 ASCII，恒等）。resolver 是 of object，用类方法。 }
type
  TColResolver = class
    function ColOf(ALine, AU16: Integer): Integer;
  end;

function TColResolver.ColOf(ALine, AU16: Integer): Integer;
begin
  Result := AU16;
end;

var
  GResolver: TColResolver;

function Wrap(const AData: string): string;
begin
  Result := '{"result":{"data":[' + AData + ']}}';
end;

{ ── ① legend 映射 ── }

procedure TestLegendMapping;
begin
  CheckEqual(Int64(Ord(tkKeyword)),
    Int64(Ord(EditorLspSemanticKindOf('keyword'))), 'keyword');
  CheckEqual(Int64(Ord(tkType)),
    Int64(Ord(EditorLspSemanticKindOf('class'))), 'class -> type');
  CheckEqual(Int64(Ord(tkString)),
    Int64(Ord(EditorLspSemanticKindOf('regexp'))), 'regexp -> string');
  CheckEqual(Int64(Ord(tkNumber)),
    Int64(Ord(EditorLspSemanticKindOf('number'))), 'number');
  CheckEqual(Int64(Ord(tkComment)),
    Int64(Ord(EditorLspSemanticKindOf('comment'))), 'comment');
  CheckEqual(Int64(Ord(tkOperator)),
    Int64(Ord(EditorLspSemanticKindOf('operator'))), 'operator');
  { 未知 / function / variable 一律 tkText 回退（不造第二套色）。 }
  CheckEqual(Int64(Ord(tkText)),
    Int64(Ord(EditorLspSemanticKindOf('function'))), 'function -> text');
  CheckEqual(Int64(Ord(tkText)),
    Int64(Ord(EditorLspSemanticKindOf('unknownKind'))), 'unknown -> text');
end;

{ ── ② full 解码 ── }

procedure TestFullDecode;
var
  F: TEditorLspSemanticFrame;
begin
  { 3 个 token：
    (deltaLine=0,start=0,len=3,type=0,keyword) → L0 [0,3)
    (deltaLine=0,start=4,len=3,type=1,type)    → L0 [4,7)（start 累加）
    (deltaLine=1,start=2,len=5,type=2,string)  → L1 [2,7)（换行重置） }
  CheckTrue(LspParseSemanticTokensFull(Wrap(
    '0,0,3,0,0, 0,4,3,1,0, 1,2,5,2,0'), Legend, F), 'full parsed');
  CheckEqual(3, F.Count, 'three tokens');
  CheckFalse(F.Malformed, 'not malformed');
  CheckFalse(F.Truncated, 'not truncated');
  CheckEqual(0, F.Tokens[0].Line, 'first line 0');
  CheckEqual(0, F.Tokens[0].ByteStart, 'first start 0');
  CheckEqual(3, F.Tokens[0].ByteLen, 'first len 3');
  CheckEqual(Int64(Ord(tkKeyword)), Int64(Ord(F.Tokens[0].Kind)),
    'first kind keyword');
  CheckEqual(4, F.Tokens[1].ByteStart, 'second start accumulates (0+4)');
  CheckEqual(Int64(Ord(tkType)), Int64(Ord(F.Tokens[1].Kind)),
    'second kind type');
  CheckEqual(1, F.Tokens[2].Line, 'third moves to line 1');
  CheckEqual(2, F.Tokens[2].ByteStart, 'third start resets on new line');
  CheckEqual(5, F.Tokens[2].ByteLen, 'third len');
  CheckEqual(0, F.Tokens[0].TokenTypeIndex, 'legend index kept');
  { 原始 data 保留供 delta。 }
  CheckEqual(15, System.Length(F.Data), 'raw data 3*5');
end;

{ ── ③ resultId ── }

procedure TestResultId;
var
  F: TEditorLspSemanticFrame;
begin
  CheckTrue(LspParseSemanticTokensFull(
    '{"result":{"resultId":"v7","data":[0,0,1,4,0]}}', Legend, F),
    'parsed with id');
  CheckEqual('v7', F.ResultId, 'resultId carried for delta');
  CheckEqual(1, F.Count, 'one token');
  CheckTrue(System.Length(F.LegendNames) = 5, 'legend stored in frame');
end;

{ ── ④ delta edits 补丁 ── }

procedure TestDeltaEdits;
var
  Base, Next: TEditorLspSemanticFrame;
begin
  { Base data = 2 token（10 uint）。 }
  CheckTrue(LspParseSemanticTokensFull(Wrap(
    '0,0,3,0,0, 0,4,2,1,0'), Legend, Base), 'base parsed');
  Base.ResultId := 'v1';
  { delta：删掉第二 token 的 5 个 uint（start=5,deleteCount=5），
    插入一个新 token（data = 1,0,4,4,0 → 新行 line1 的 number）。 }
  CheckTrue(LspApplySemanticTokensDelta(
    '{"result":{"resultId":"v2","edits":[' +
    '{"start":5,"deleteCount":5,"data":[1,0,4,4,0]}]}}',
    Base, Next), 'delta applied');
  CheckEqual('v2', Next.ResultId, 'delta resultId');
  CheckEqual(2, Next.Count, 'two tokens after patch');
  CheckEqual(0, Next.Tokens[0].Line, 'first token unchanged');
  CheckEqual(1, Next.Tokens[1].Line, 'patched token on line 1');
  CheckEqual(Int64(Ord(tkNumber)), Int64(Ord(Next.Tokens[1].Kind)),
    'patched kind number');
  CheckEqual(10, System.Length(Next.Data), 'data length preserved');
  { 越界 edit → 零副作用（保留上一帧）。 }
  CheckFalse(LspApplySemanticTokensDelta(
    '{"result":{"edits":[{"start":999,"deleteCount":1}]}}',
    Next, Base), 'out-of-range delta refused');
  { 审计 L0#10：start=2^32 旧写法回绕成 0，会静默篡改第 0 个元素且
    返回 True；必须像其它越界一样 fail-soft 拒绝、保持上一帧零副作用。 }
  CheckFalse(LspApplySemanticTokensDelta(
    '{"result":{"edits":[{"start":4294967296,"deleteCount":5,'
    + '"data":[9,9,9,9,9]}]}}', Next, Base),
    'wrapped huge delta start refused');
  CheckEqual(10, System.Length(Base.Data), 'refused delta keeps base data len');
  CheckEqual(0, Base.Data[0], 'refused delta keeps first uint');
end;

{ ── ⑤ delta 全量形 + 多 edit 顺序 ── }

procedure TestDeltaFullAndMultiEdit;
var
  Base, Next: TEditorLspSemanticFrame;
begin
  LspParseSemanticTokensFull(Wrap('0,0,1,0,0, 0,2,1,1,0'), Legend, Base);
  { server 回全量 data 当 delta 应答。 }
  CheckTrue(LspApplySemanticTokensDelta(Wrap('1,0,2,2,0'),
    Base, Next), 'full-shaped delta accepted');
  CheckEqual(1, Next.Count, 'one token from full-shaped delta');
  CheckEqual(1, Next.Tokens[0].Line, 'line 1');
  { 多 edit 按序作用于 evolving 数组：先删 5，再在 start=0 插 5。 }
  CheckTrue(LspApplySemanticTokensDelta(
    '{"result":{"edits":[' +
    '{"start":5,"deleteCount":5},' +
    '{"start":0,"deleteCount":0,"data":[0,0,9,4,0]}]}}',
    Base, Next), 'two sequential edits applied');
  CheckEqual(2, Next.Count, 'two tokens after multi-edit');
  CheckEqual(9, Next.Tokens[0].ByteLen, 'first token is the inserted one');
end;

{ ── ⑥ 行视图覆盖 ── }

procedure TestLineView;
var
  F: TEditorLspSemanticFrame;
  Buf: array[0..7] of TTuiTokenSpan;
  N: Integer;
begin
  LspParseSemanticTokensFull(Wrap(
    '0,0,3,0,0, 0,4,2,1,0, 1,1,4,2,0'), Legend, F);
  EditorLspSemanticTokensOfLine(F, 0, 10, @GResolver.ColOf, @Buf[0], 8, N);
  CheckEqual(2, N, 'two tokens on line 0');
  CheckEqual(0, Buf[0].ByteFrom, 'first from');
  CheckEqual(3, Buf[0].ByteLen, 'first len');
  CheckEqual(Int64(Ord(tkKeyword)), Int64(Ord(Buf[0].Kind)), 'first kind');
  EditorLspSemanticTokensOfLine(F, 1, 10, @GResolver.ColOf, @Buf[0], 8, N);
  CheckEqual(1, N, 'one token on line 1');
  CheckEqual(1, Buf[0].ByteFrom, 'line1 token from');
  { 视口钳制：lineByteLen=2 时第二个 token 被裁掉。 }
  EditorLspSemanticTokensOfLine(F, 0, 2, @GResolver.ColOf, @Buf[0], 8, N);
  CheckEqual(1, N, 'out-of-window token clipped');
  CheckEqual(2, Buf[0].ByteLen, 'len clipped to window');
  { 空行 → 0 条（回退到语法 token 由页控负责）。 }
  EditorLspSemanticTokensOfLine(F, 99, 10, @GResolver.ColOf, @Buf[0], 8, N);
  CheckEqual(0, N, 'absent line yields no semantic tokens');
end;

{ ── ⑦ inlay 两形 ── }

procedure TestInlayHints;
var
  H, Line: TEditorLspInlayHintArray;
begin
  CheckTrue(LspParseInlayHints('{"result":[' +
    '{"position":{"line":2,"character":7},"label":": Int",' +
    '"paddingLeft":true},' +
    '{"position":{"line":2,"character":9},' +
    '"label":[{"value":": "},{"value":"String"}]},' +
    '{"position":{"line":5,"character":0},"label":"ignored"}]}', H),
    'inlay parsed');
  CheckEqual(3, System.Length(H), 'three hints');
  CheckEqual(2, H[0].Line, 'hint line');
  CheckEqual(7, H[0].Character, 'hint char');
  CheckEqual(': Int', H[0].Text, 'string label');
  CheckTrue(H[0].PaddingLeft, 'paddingLeft');
  CheckEqual(': String', H[1].Text, 'labelPart array joined');
  EditorLspInlayHintsOfLine(H, 2, Line);
  CheckEqual(2, System.Length(Line), 'two hints on line 2');
  EditorLspInlayHintsOfLine(H, 5, Line);
  CheckEqual(1, System.Length(Line), 'one hint on line 5');
  { null / 空 / 畸形 fail-soft → 合法空数组。 }
  CheckTrue(LspParseInlayHints('null', H), 'null legal');
  CheckEqual(0, System.Length(H), 'null empty');
  CheckTrue(LspParseInlayHints('{"result":[]}', H), 'empty legal');
  CheckEqual(0, System.Length(H), 'empty array');
  CheckTrue(LspParseInlayHints('{oops', H), 'malformed fail-soft');
  CheckEqual(0, System.Length(H), 'malformed empty');
  { 审计 L0#10：Int64 坐标旧写法回绕（2^32→0、2^31→负极大值）会把
    hint 渲染到错误位置；必须饱和钳到非负 Integer 界。 }
  CheckTrue(LspParseInlayHints('{"result":[{"position":'
    + '{"line":4294967296,"character":2147483648},'
    + '"label":"huge"}]}', H), 'huge inlay coords parsed');
  CheckEqual(1, System.Length(H), 'huge inlay one hint');
  CheckEqual(High(Integer), H[0].Line, 'huge line saturated non-negative');
  CheckEqual(High(Integer), H[0].Character,
    'huge character saturated non-negative');
  CheckTrue(LspParseInlayHints('', H), 'empty string legal');
end;

{ ── ⑧ 畸形 / 帽 / 帧值语义 ── }

procedure TestMalformedAndCap;
var
  F: TEditorLspSemanticFrame;
  LBig: string;
  LI, LP: Integer;
begin
  { 非 5 倍数 → Malformed。 }
  CheckFalse(LspParseSemanticTokensFull(Wrap('0,0,3,0'), Legend, F),
    'non-multiple-of-5 rejected');
  CheckTrue(F.Malformed, 'malformed flag');
  CheckFalse(LspParseSemanticTokensFull('', Legend, F), 'empty rejected');
  CheckFalse(LspParseSemanticTokensFull('{oops', Legend, F),
    'bad json rejected');
  CheckFalse(LspParseSemanticTokensFull('{"result":null}', Legend, F),
    'null-result rejected');
  { 帽：造 21000 个 token（105000 uint）→ 截到 20000 + Truncated。
    用预分配 + 定长写入，不逐次字符串拼接（首版 O(n^2) 让负控跑 55s，
    卡片「测试 ≤ 60s」要求单腿不能吃满预算）。 }
  System.SetLength(LBig, 21000 * 12);   { 每组 '0,1,1,0,0,' 最长 12 字节 }
  LP := 1;
  for LI := 0 to 20999 do
  begin
    if LI > 0 then
    begin
      LBig[LP] := ',';
      Inc(LP);
    end;
    LBig[LP] := '0'; LBig[LP+1] := ','; LBig[LP+2] := '1';
    LBig[LP+3] := ','; LBig[LP+4] := '1'; LBig[LP+5] := ',';
    LBig[LP+6] := '0'; LBig[LP+7] := ','; LBig[LP+8] := '0';
    Inc(LP, 9);
  end;
  System.SetLength(LBig, LP - 1);
  CheckTrue(LspParseSemanticTokensFull(Wrap(LBig), Legend, F),
    'huge full parsed (capped)');
  CheckEqual(kEditorLspSemanticMaxTokens, F.Count, 'capped at 20000');
  CheckTrue(F.Truncated, 'truncated flagged');
  { 帧是值类型：重置后不含陈旧数据（关闭零开销 = 纯函数不自行请求，
    本叶没有 Create/Request/线程入口）。 }
  CheckFalse(F.Malformed, 'capped frame still well-formed');
end;

{ ── ⑨ T6.4 L2：delta params 安全构造（转义 / 保形 / fail-soft） ── }

procedure TestDeltaParamsBuilder;
var
  LJson: string;
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
begin
  { opaque resultId 含引号/反斜杠/换行：必须转义，不能裸拼成非法 JSON。 }
  LJson := LspBuildSemanticDeltaParams(
    '{"textDocument":{"uri":"file:///w/a.pas"}}', 'v"1\\2'#10'3');
  CheckTrue(Pos('file:///w/a.pas', LJson) > 0, 'original params preserved');
  CheckTrue(Pos('previousResultId', LJson) > 0, 'previousResultId present');
  CheckTrue(Pos('v\"1', LJson) > 0, 'quote escaped');
  CheckTrue(Pos('\\2', LJson) > 0, 'backslash escaped');
  CheckTrue(Pos('\n', LJson) > 0, 'newline escaped');
  { 用 core JsonParse 回读：合法 JSON + 字段值无损 + 原字段保形。 }
  LDoc := JsonParse(LJson);
  CheckFalse(LDoc.HasError, 'generated params are valid JSON');
  LRoot := LDoc.Root;
  CheckTrue(LRoot.IsObject, 'root is object');
  CheckEqual('v"1\\2'#10'3',
    JsonStrField(LRoot, 'previousResultId'), 'opaque id round-trips');
  CheckTrue(LRoot.ObjectHas('textDocument'), 'original params shape kept');
  { 同名键不重复入（幂等）：回读后仍只有一个 previousResultId。 }
  LJson := LspBuildSemanticDeltaParams(
    '{"previousResultId":"old","a":1}', 'new');
  LDoc := JsonParse(LJson);
  CheckFalse(LDoc.HasError, 'idempotent rebuild valid JSON');
  CheckEqual('new', JsonStrField(LDoc.Root, 'previousResultId'),
    'new id wins over duplicate key');
  CheckEqual(Int64(1), JsonIntField(LDoc.Root, 'a'), 'other field preserved');
  { 畸形 / 非对象 / 空 → ''（页控据此不发 delta 请求）。 }
  CheckEqual('', LspBuildSemanticDeltaParams('', 'v1'), 'empty params rejected');
  CheckEqual('', LspBuildSemanticDeltaParams('{bad', 'v1'),
    'malformed params rejected');
  CheckEqual('', LspBuildSemanticDeltaParams('[1,2]', 'v1'),
    'non-object params rejected');
end;

var
  T: TTestSuite;

begin
  GResolver := TColResolver.Create;
  T := TTestSuite.Create('tui.editor.lsp.semantics');
  T.Test('semantic legend mapping (T6.4)', @TestLegendMapping);
  T.Test('semantic full decode (T6.4)', @TestFullDecode);
  T.Test('semantic resultId (T6.4)', @TestResultId);
  T.Test('semantic delta edits (T6.4)', @TestDeltaEdits);
  T.Test('semantic delta full/multi (T6.4)', @TestDeltaFullAndMultiEdit);
  T.Test('semantic line view (T6.4)', @TestLineView);
  T.Test('inlay hints (T6.4)', @TestInlayHints);
  T.Test('semantic malformed/cap (T6.4)', @TestMalformedAndCap);
  T.Test('semantic delta params builder (T6.4 L2)',
    @TestDeltaParamsBuilder);
  if not T.Run then
    Halt(1);
  GResolver.Free;
end.
