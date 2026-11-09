program test_problems;

{ T6.2 L3 — 问题面板纯模型门测：
  ① store → 扁平问题快照：severity 过滤/总数/稳定排序（发布序无关）；
  ② 导航：位置索引/前进/后退/环绕/空列表；跨 URI 顺序；
  ③ file:// URI → 本地路径（percent/localhost/盘符/远端 host/非 file）；
  ④ 行文/标题/空态纯函数（1-based 行列、异文件名前缀、severity 位图）；
  ⑤ 失效契约：publish 后未 Invalidate 返回旧快照，Invalidate 后重建。
  失败即 Halt(1)。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.text.buffer,
  code888.tui.editor.diagnostics,
  code888.tui.editor.problems;

const
  kUriA = 'file:///a.pas';
  kUriB = 'file:///b.pas';
  kTextA = 'abcdef'#10'ghij';
  kTextB = 'xyz';

function JsonA: string;
begin
  { 故意乱序发布（warning → error → hint → info），验证按字节稳定排序。 }
  Result := '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":3}},"severity":2,"message":"warn"},'
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1,"message":"boom"},'
    + '{"range":{"start":{"line":1,"character":0},'
    + '"end":{"line":1,"character":0}},"severity":4,"message":"hint"},'
    + '{"range":{"start":{"line":1,"character":1},'
    + '"end":{"line":1,"character":2}},"severity":3,"message":"info"}'
    + ']}';
end;

function JsonB: string;
begin
  Result := '{"uri":"' + kUriB + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":2}},"severity":1,"message":"other"}'
    + ']}';
end;

function JsonAOne: string;
begin
  Result := '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1,"message":"only"}'
    + ']}';
end;

procedure TestFilterAndSnapshot;
var
  Store: TEditorDiagnosticStore;
  BufA, BufB: TTextBuffer;
  Probs: TEditorProblems;
  P: TEditorProblem;
begin
  BufA := TTextBuffer.Create(kTextA);
  BufB := TTextBuffer.Create(kTextB);
  Store := TEditorDiagnosticStore.Create;
  Probs := TEditorProblems.Create(Store);
  try
    CheckTrue(Store.ApplyPublish(JsonA, BufA), 'publish A');
    CheckTrue(Store.ApplyPublish(JsonB, BufB), 'publish B');
    CheckEqual(5, Probs.Count, 'snapshot count');
    CheckEqual(5, Probs.TotalCount, 'total count');

    P := Probs.Get(0);
    CheckTrue(P.Uri = kUriA, 'sort: A first');
    CheckEqual(Int64(0), P.StartByte, 'sort: error byte first');
    CheckEqual(Int64(Ord(edsError)), Int64(Ord(P.Severity)),
      'sort: error first');
    CheckTrue(P.Message = 'boom', 'sort: error message');
    P := Probs.Get(1);
    CheckEqual(Int64(1), P.StartByte, 'sort: warning byte');
    P := Probs.Get(2);
    CheckEqual(Int64(7), P.StartByte, 'sort: zero-width hint byte');
    P := Probs.Get(3);
    CheckEqual(Int64(8), P.StartByte, 'sort: info byte');
    P := Probs.Get(4);
    CheckTrue(P.Uri = kUriB, 'sort: B after A');

    Probs.SetFilter([edsError]);
    CheckEqual(2, Probs.Count, 'error-only count');
    CheckEqual(5, Probs.TotalCount, 'total unaffected by filter');
    CheckTrue(Probs.Get(0).Uri = kUriA, 'error filter A');
    CheckTrue(Probs.Get(1).Uri = kUriB, 'error filter B');
    CheckEqual(Int64(Ord(edsError)), Int64(Ord(Probs.Get(1).Severity)),
      'filter keeps only errors');

    Probs.SetFilter([]);
    CheckEqual(0, Probs.Count, 'empty mask hides all');
    CheckEqual(0, System.Length(Probs.Items), 'empty snapshot');

    Probs.SetFilter(EditorProblemAllSeverities);
    CheckEqual(5, Probs.Count, 'all mask restores');

    CheckFalse(Probs.ToggleSeverity(edsHint), 'toggle hint off');
    CheckEqual(4, Probs.Count, 'hint hidden');
    CheckTrue(Probs.ToggleSeverity(edsHint), 'toggle hint on');
    CheckEqual(5, Probs.Count, 'hint restored');

    { 失效契约：store 变了但未 Invalidate → 旧快照；Invalidate 后重建。 }
    CheckTrue(Store.ApplyPublish(JsonAOne, BufA), 'republish A one');
    CheckEqual(5, Probs.Count, 'stale until invalidate');
    Probs.Invalidate;
    CheckEqual(2, Probs.Count, 'rebuild after invalidate');
    CheckTrue(Probs.Get(0).Message = 'only', 'rebuild reflects store');
  finally
    Probs.Free;
    Store.Free;
    BufB.Free;
    BufA.Free;
  end;
end;

procedure TestNavigation;
var
  Store: TEditorDiagnosticStore;
  BufA, BufB: TTextBuffer;
  Probs: TEditorProblems;
begin
  BufA := TTextBuffer.Create(kTextA);
  BufB := TTextBuffer.Create(kTextB);
  Store := TEditorDiagnosticStore.Create;
  Probs := TEditorProblems.Create(Store);
  try
    CheckTrue(Store.ApplyPublish(JsonA, BufA), 'nav publish A');
    CheckTrue(Store.ApplyPublish(JsonB, BufB), 'nav publish B');

    CheckEqual(0, Probs.PositionOf(kUriA, 0), 'position at first');
    CheckEqual(1, Probs.PositionOf(kUriA, 1), 'position at warning');
    CheckEqual(2, Probs.PositionOf(kUriA, 4), 'position after warning');
    CheckEqual(4, Probs.PositionOf(kUriA, 9), 'position falls to next file');
    CheckEqual(5, Probs.PositionOf(kUriB, 2), 'position past end = count');
    CheckEqual(0, Probs.PositionOf('', 0), 'empty uri starts at first');

    CheckEqual(1, Probs.StepFrom(kUriA, 0, 1), 'next from first');
    CheckEqual(2, Probs.StepFrom(kUriA, 1, 1), 'next skips current byte');
    CheckEqual(4, Probs.StepFrom(kUriA, 99, 1), 'next crosses file');
    CheckEqual(0, Probs.StepFrom(kUriB, 1, 1), 'next wraps to first');
    CheckEqual(4, Probs.StepFrom(kUriA, 0, -1), 'prev wraps to last');
    CheckEqual(0, Probs.StepFrom(kUriA, 1, -1), 'prev from warning');
    CheckEqual(4, Probs.StepFrom(kUriA, 99, 0), 'zero delta = at or after');

    CheckEqual(2, Probs.InitialIndex(kUriA, 4), 'initial at hint');
    CheckEqual(4, Probs.InitialIndex(kUriA, 99), 'initial crosses file');
    CheckEqual(0, Probs.InitialIndex(kUriB, 99), 'initial wraps');

    Probs.SetFilter([]);
    CheckEqual(-1, Probs.StepFrom(kUriA, 0, 1), 'empty list step -1');
    CheckEqual(-1, Probs.StepFrom(kUriA, 0, -1), 'empty list back -1');
    CheckEqual(0, Probs.InitialIndex(kUriA, 0), 'empty initial 0');
  finally
    Probs.Free;
    Store.Free;
    BufB.Free;
    BufA.Free;
  end;
end;

procedure TestUriAndText;
var
  P: TEditorProblem;
begin
  CheckTrue(EditorProblemUriToPath('file:///home/a%20b.pas') =
    '/home/a b.pas', 'percent space');
  CheckTrue(EditorProblemUriToPath('file:///tmp/%E4%B8%AD.pas') =
    '/tmp/' + #$E4#$B8#$AD + '.pas', 'percent utf8');
  CheckTrue(EditorProblemUriToPath('file://localhost/tmp/x.pas') =
    '/tmp/x.pas', 'localhost host');
  CheckTrue(EditorProblemUriToPath('file:///C:/x.pas') = 'C:/x.pas',
    'windows drive');
  CheckTrue(EditorProblemUriToPath('file://server/x.pas') = '',
    'remote host rejected');
  CheckTrue(EditorProblemUriToPath('untitled:foo') = '',
    'non-file rejected');
  CheckTrue(EditorProblemUriToPath('file:///home/a+b.pas') =
    '/home/a+b.pas', 'plus stays literal');
  CheckTrue(EditorProblemUriToPath('file:///home/a%2Bb.pas') =
    '/home/a+b.pas', 'percent plus');
  { 审计 L1#20：URI scheme 按 RFC 大小写不敏感，且与 locations/edits 的
    URI→路径解析器同口径（那两处已用 LowerCase）。旧实现大小写敏感会让
    FILE:// 退化成空路径、面板改显示 URI 原串。 }
  CheckTrue(EditorProblemUriToPath('FILE:///home/a%20b.pas') =
    '/home/a b.pas', 'uppercase scheme accepted');
  CheckTrue(EditorProblemUriToPath('File://localhost/tmp/x.pas') =
    '/tmp/x.pas', 'mixed-case scheme + localhost');

  P := Default(TEditorProblem);
  P.Uri := kUriA;
  P.Path := '/home/src/diag.pas';
  P.Severity := edsError;
  P.Line := 11;
  P.Character := 4;
  P.Message := 'boom';
  P.Source := 'lsp';
  P.Code := '42';
  CheckTrue(EditorProblemLineCol(P) = '12:5', '1-based line/col');
  CheckTrue(EditorProblemRowText(P, kUriA) = '12:5  boom  [lsp 42]',
    'same-file row text');
  CheckTrue(EditorProblemRowText(P, kUriB) =
    'diag.pas:12:5  boom  [lsp 42]', 'foreign-file row text');

  CheckTrue(EditorProblemTitle(3, 5,
    [edsError, edsWarning]) = ' 问题 · 3/5 条 · EW', 'filtered title');
  CheckTrue(EditorProblemTitle(5, 5,
    EditorProblemAllSeverities) = ' 问题 · 5 条', 'all-visible title');
  CheckTrue(EditorProblemTitle(0, 5, []) = ' 问题 · 0/5 条 · -',
    'empty mask title');
  CheckTrue(EditorProblemEmptyText(True) = '无匹配问题 · 1-4 调整筛选',
    'filtered empty text');
  CheckTrue(EditorProblemEmptyText(False) = '无诊断', 'no diagnostic text');
end;

procedure TestEmptyStore;
var
  Store: TEditorDiagnosticStore;
  Probs: TEditorProblems;
begin
  Store := TEditorDiagnosticStore.Create;
  Probs := TEditorProblems.Create(Store);
  try
    CheckEqual(0, Probs.Count, 'empty store count');
    CheckEqual(0, Probs.TotalCount, 'empty store total');
    CheckEqual(0, System.Length(Probs.Items), 'empty items');
    CheckEqual(-1, Probs.StepFrom(kUriA, 0, 1), 'empty step');
    CheckEqual(0, Probs.InitialIndex(kUriA, 0), 'empty initial');
    CheckTrue(Probs.Get(0).Uri = '', 'out-of-range get default');
  finally
    Probs.Free;
    Store.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('editor.problems');
  T.Test('problems filter/snapshot (T6.2)', @TestFilterAndSnapshot);
  T.Test('problems navigation (T6.2)', @TestNavigation);
  T.Test('problems uri/text (T6.2)', @TestUriAndText);
  T.Test('problems empty store (T6.2)', @TestEmptyStore);
  if not T.Run then
    Halt(1);
end.
