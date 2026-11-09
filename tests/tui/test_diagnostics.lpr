program test_diagnostics;

{**
 * T6.2 L1 — editor.diagnostics 纯模型门测。
 *
 * 覆盖：
 *   · LSP (line, UTF-16 character) → UTF-8 字节（ASCII/CJK/emoji/CRLF/越界）；
 *   · severity 映射/名称/排序；
 *   · publishDiagnostics 解析（source/code/message、跨行 range）；
 *   · per-URI 整组替换、空数组/null 清除、Clear/ClearAll、多文件隔离；
 *   · 畸形 JSON/缺 uri/非数组 fail-soft 不改旧数据；
 *   · per-file 帽 + Dropped；1000 条不截断（默认帽 4096）。
 * 失败即 Halt(1)。零 IO/线程。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  nextpas.core.text.buffer,
  nextpas.core.text.conv,
  code888.tui.editor.diagnostics;

const
  kText = 'abc' + #10 + '中文x' + #10 + 'a' + #$F0#$9F#$98#$80 + 'b';
  kUriA = 'file:///a.pas';
  kUriB = 'file:///b.pas';

function MakeBuf(const AText: string): TTextBuffer;
begin
  Result := TTextBuffer.Create(AText);
end;

procedure TestBytePosition;
var
  Buf: TTextBuffer;
begin
  Buf := MakeBuf(kText);
  try
    CheckEqual(Int64(0), EditorDiagnosticByteOfPosition(Buf, 0, 0),
      'byte pos line0 char0');
    CheckEqual(Int64(3), EditorDiagnosticByteOfPosition(Buf, 0, 3),
      'byte pos line0 end');
    CheckEqual(Int64(3), EditorDiagnosticByteOfPosition(Buf, 0, 99),
      'byte pos line0 overlong clamps to EOL');
    CheckEqual(Int64(4), EditorDiagnosticByteOfPosition(Buf, 1, 0),
      'byte pos line1 start');
    CheckEqual(Int64(10), EditorDiagnosticByteOfPosition(Buf, 1, 2),
      'byte pos CJK two units');
    CheckEqual(Int64(11), EditorDiagnosticByteOfPosition(Buf, 1, 3),
      'byte pos CJK line end');
    CheckEqual(Int64(12), EditorDiagnosticByteOfPosition(Buf, 2, 0),
      'byte pos emoji line start');
    CheckEqual(Int64(13), EditorDiagnosticByteOfPosition(Buf, 2, 1),
      'byte pos after ascii');
    CheckEqual(Int64(17), EditorDiagnosticByteOfPosition(Buf, 2, 3),
      'byte pos after emoji surrogate pair');
    CheckEqual(Int64(17), EditorDiagnosticByteOfPosition(Buf, 2, 2),
      'byte pos mid-surrogate clamps forward');
    CheckEqual(Int64(18), EditorDiagnosticByteOfPosition(Buf, 3, 0),
      'byte pos beyond last line = EOF');
    CheckEqual(Int64(0), EditorDiagnosticByteOfPosition(nil, 0, 0),
      'nil buffer is 0');
  finally
    Buf.Free;
  end;

  Buf := MakeBuf('ab' + #13#10 + 'cd');
  try
    CheckEqual(Int64(2), EditorDiagnosticByteOfPosition(Buf, 0, 2),
      'CRLF line0 end excludes CRLF');
    CheckEqual(Int64(4), EditorDiagnosticByteOfPosition(Buf, 1, 0),
      'CRLF line1 starts after CRLF');
    CheckEqual(Int64(5), EditorDiagnosticByteOfPosition(Buf, 1, 1),
      'CRLF line1 char1');
  finally
    Buf.Free;
  end;
end;

procedure TestSeverity;
begin
  CheckEqual(Int64(Ord(edsError)),
    Int64(Ord(EditorDiagnosticSeverityOfLsp(1))), 'lsp 1 error');
  CheckEqual(Int64(Ord(edsWarning)),
    Int64(Ord(EditorDiagnosticSeverityOfLsp(2))), 'lsp 2 warning');
  CheckEqual(Int64(Ord(edsInformation)),
    Int64(Ord(EditorDiagnosticSeverityOfLsp(3))), 'lsp 3 information');
  CheckEqual(Int64(Ord(edsHint)),
    Int64(Ord(EditorDiagnosticSeverityOfLsp(4))), 'lsp 4 hint');
  CheckEqual(Int64(Ord(edsInformation)),
    Int64(Ord(EditorDiagnosticSeverityOfLsp(0))), 'lsp 0 defaults info');
  CheckEqual(Int64(Ord(edsInformation)),
    Int64(Ord(EditorDiagnosticSeverityOfLsp(99))), 'lsp 99 defaults info');
  CheckEqual('error', EditorDiagnosticSeverityName(edsError), 'error name');
  CheckEqual('warning', EditorDiagnosticSeverityName(edsWarning),
    'warning name');
  CheckEqual('information', EditorDiagnosticSeverityName(edsInformation),
    'information name');
  CheckEqual('hint', EditorDiagnosticSeverityName(edsHint), 'hint name');
  CheckTrue(EditorDiagnosticSeverityRank(edsError) <
    EditorDiagnosticSeverityRank(edsWarning), 'rank error before warning');
  CheckTrue(EditorDiagnosticSeverityRank(edsWarning) <
    EditorDiagnosticSeverityRank(edsInformation), 'rank warning before info');
  CheckTrue(EditorDiagnosticSeverityRank(edsInformation) <
    EditorDiagnosticSeverityRank(edsHint), 'rank info before hint');
end;

procedure TestApplyPublish;
const
  kJson = '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":3}},"severity":1,'
    + '"source":"pascal","message":"boom","code":"E1"},'
    + '{"range":{"start":{"line":1,"character":0},'
    + '"end":{"line":1,"character":2}},"severity":2,'
    + '"message":"warn","code":42},'
    + '{"range":{"start":{"line":2,"character":1},'
    + '"end":{"line":2,"character":3}},"severity":4,'
    + '"message":"hint"}]}';
var
  Buf: TTextBuffer;
  Store: TEditorDiagnosticStore;
  D: TEditorDiagnostic;
begin
  Buf := MakeBuf(kText);
  Store := TEditorDiagnosticStore.Create;
  try
    CheckTrue(Store.ApplyPublish(kJson, Buf), 'apply publish');
    CheckEqual(3, Store.Count, 'three diagnostics');
    CheckEqual(1, Store.FileCount, 'one file');
    CheckEqual(kUriA, Store.FileUri(0), 'file uri');
    CheckEqual(1, Store.CountBySeverity(edsError), 'error count');
    CheckEqual(1, Store.CountBySeverity(edsWarning), 'warning count');
    CheckEqual(1, Store.CountBySeverity(edsHint), 'hint count');
    CheckEqual(0, Store.CountBySeverity(edsInformation), 'info count');

    D := Store.Get(0);
    CheckEqual('error', EditorDiagnosticSeverityName(D.Severity),
      'first severity');
    CheckEqual(Int64(1), D.StartByte, 'first start byte');
    CheckEqual(Int64(3), D.EndByte, 'first end byte');
    CheckEqual('pascal', D.Source, 'first source');
    CheckEqual('boom', D.Message, 'first message');
    CheckEqual('E1', D.Code, 'string code');

    D := Store.Get(1);
    CheckEqual(Int64(4), D.StartByte, 'second start byte');
    CheckEqual(Int64(10), D.EndByte, 'second end byte');
    CheckEqual('42', D.Code, 'numeric code stringified');

    D := Store.Get(2);
    CheckEqual(Int64(Ord(edsHint)), Int64(Ord(D.Severity)),
      'third severity hint');
    CheckEqual(Int64(13), D.StartByte, 'third start byte');
    CheckEqual(Int64(17), D.EndByte, 'third end byte');
  finally
    Store.Free;
    Buf.Free;
  end;
end;

procedure TestReplaceClearAndFiles;
const
  kOne = '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1,"message":"one"}]}';
  kTwo = '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":2}},"severity":2,"message":"two"}]}';
  kEmpty = '{"uri":"' + kUriA + '","diagnostics":[]}';
  kNull = '{"uri":"' + kUriA + '","diagnostics":null}';
  kOther = '{"uri":"' + kUriB + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":0}},"severity":3,"message":"other"}]}';
var
  Buf: TTextBuffer;
  Store: TEditorDiagnosticStore;
begin
  Buf := MakeBuf(kText);
  Store := TEditorDiagnosticStore.Create;
  try
    CheckTrue(Store.ApplyPublish(kOne, Buf), 'apply one');
    CheckEqual('one', Store.Get(0).Message, 'one message');
    CheckTrue(Store.ApplyPublish(kTwo, Buf), 'replace');
    CheckEqual(1, Store.Count, 'replace keeps one');
    CheckEqual('two', Store.Get(0).Message, 'replaced message');
    CheckEqual(1, Store.FileCount, 'replace keeps one file');

    CheckTrue(Store.ApplyPublish(kOther, Buf), 'apply other file');
    CheckEqual(2, Store.FileCount, 'two files');
    CheckEqual(2, Store.Count, 'two diagnostics total');
    CheckEqual(kUriA, Store.FileUri(0), 'file order A');
    CheckEqual(kUriB, Store.FileUri(1), 'file order B');

    Store.Clear(kUriA);
    CheckEqual(1, Store.FileCount, 'clear one file');
    CheckEqual(kUriB, Store.FileUri(0), 'remaining file B');

    CheckTrue(Store.ApplyPublish(kEmpty, Buf), 'empty array accepted');
    CheckEqual(1, Store.FileCount, 'empty array leaves other files');
    CheckEqual(kUriB, Store.FileUri(0), 'empty array keeps file B');
    CheckTrue(Store.ApplyPublish(kOne, Buf), 'reapply after empty');
    CheckEqual(2, Store.FileCount, 'reapply adds file A');
    CheckTrue(Store.ApplyPublish(kNull, Buf), 'null diagnostics accepted');
    CheckEqual(1, Store.FileCount, 'null clears only file A');
    CheckEqual(1, Store.Count, 'null leaves file B diagnostic');
    Store.ClearAll;
    CheckEqual(0, Store.Count, 'clear all count');
    CheckEqual(0, Store.FileCount, 'clear all files');
  finally
    Store.Free;
    Buf.Free;
  end;
end;

procedure TestMalformedKeepsData;
const
  kGood = '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1,"message":"keep"}]}';
var
  Buf: TTextBuffer;
  Store: TEditorDiagnosticStore;
begin
  Buf := MakeBuf(kText);
  Store := TEditorDiagnosticStore.Create;
  try
    CheckTrue(Store.ApplyPublish(kGood, Buf), 'seed good');
    CheckFalse(Store.ApplyPublish('not json', Buf), 'bad json rejected');
    CheckFalse(Store.ApplyPublish('{"diagnostics":[]}', Buf),
      'missing uri rejected');
    CheckFalse(Store.ApplyPublish('{"uri":"' + kUriA + '","diagnostics":7}',
      Buf), 'non-array rejected');
    CheckFalse(Store.ApplyPublish('', Buf), 'empty params rejected');
    CheckEqual(1, Store.Count, 'old data intact after malformed');
    CheckEqual('keep', Store.Get(0).Message, 'old message intact');
  finally
    Store.Free;
    Buf.Free;
  end;
end;

procedure TestCapAndMany;
const
  kFour = '{"uri":"' + kUriA + '","diagnostics":['
    + '{"message":"1"},{"message":"2"},{"message":"3"},{"message":"4"}]}';
var
  Buf: TTextBuffer;
  Store: TEditorDiagnosticStore;
  LJson: string;
  I: Integer;
begin
  Buf := MakeBuf(kText);
  Store := TEditorDiagnosticStore.Create(2);
  try
    CheckTrue(Store.ApplyPublish(kFour, Buf), 'cap apply');
    CheckEqual(2, Store.Count, 'cap keeps two');
    CheckEqual(Int64(2), Store.Dropped, 'cap dropped two');
  finally
    Store.Free;
  end;

  Store := TEditorDiagnosticStore.Create;
  try
    LJson := '{"uri":"' + kUriA + '","diagnostics":[';
    for I := 0 to 999 do
    begin
      if I > 0 then
        LJson := LJson + ',';
      LJson := LJson + '{"range":{"start":{"line":0,"character":0},'
        + '"end":{"line":0,"character":1}},"severity":1,"message":"m"}';
    end;
    LJson := LJson + ']}';
    CheckTrue(Store.ApplyPublish(LJson, Buf), '1000 apply');
    CheckEqual(1000, Store.Count, '1000 diagnostics kept');
    CheckEqual(1000, Store.CountBySeverity(edsError), '1000 errors');
    CheckEqual(Int64(0), Store.Dropped, '1000 under cap');
  finally
    Store.Free;
    Buf.Free;
  end;
end;

type
  TDiagResolver = class
  public
    Buf: TTextBuffer;
    function Resolve(ALine, ACharacter: Integer): Int64;
  end;

function TDiagResolver.Resolve(ALine, ACharacter: Integer): Int64;
begin
  Result := EditorDiagnosticByteOfPosition(Buf, ALine, ACharacter);
end;

procedure TestSignSpansAndResolver;
const
  kSpanText = 'abcdef'#10'ghij';
  kUri = 'file:///span.pas';
  kSpans = '{"uri":"' + kUri + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":3}},"severity":1,"message":"e1"},'
    + '{"range":{"start":{"line":0,"character":3},'
    + '"end":{"line":0,"character":5}},"severity":2,"message":"w"},'
    + '{"range":{"start":{"line":0,"character":5},'
    + '"end":{"line":0,"character":6}},"severity":1,"message":"e2"},'
    + '{"range":{"start":{"line":1,"character":1},'
    + '"end":{"line":1,"character":1}},"severity":4,"message":"h"}]}';
  kOther = '{"uri":"file:///other.pas","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1},'
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":2}},"severity":1}]}';
  kMerge = '{"uri":"' + kUri + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1},'
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":2}},"severity":1}]}';
var
  Buf: TTextBuffer;
  Res: TDiagResolver;
  Store, Store2, LCapped: TEditorDiagnosticStore;
  Spans: TEditorDiagnosticSpanArray;
  N: Integer;
  Sev: TEditorDiagnosticSeverity;
begin
  CheckEqual(Int64(Ord('E')),
    Int64(Ord(EditorDiagnosticSeveritySign(edsError))), 'sign E');
  CheckEqual(Int64(Ord('W')),
    Int64(Ord(EditorDiagnosticSeveritySign(edsWarning))), 'sign W');
  CheckEqual(Int64(Ord('I')),
    Int64(Ord(EditorDiagnosticSeveritySign(edsInformation))), 'sign I');
  CheckEqual(Int64(Ord('H')),
    Int64(Ord(EditorDiagnosticSeveritySign(edsHint))), 'sign H');

  CheckEqual(Int64(10), EditorDiagnosticByteOfLineText('中文x', 4, 2),
    'line text resolver CJK units');

  Buf := TTextBuffer.Create(kSpanText);
  Res := TDiagResolver.Create;
  Res.Buf := Buf;
  Store := TEditorDiagnosticStore.Create;
  Store2 := TEditorDiagnosticStore.Create;
  LCapped := TEditorDiagnosticStore.Create(1);
  try
    CheckTrue(Store.ApplyPublishEx(kSpans, kUri, @Res.Resolve),
      'apply publish ex');
    CheckEqual(4, Store.Count, 'four diagnostics');
    CheckEqual(Int64(1), Store.Get(0).StartByte, 'mapped start byte');
    CheckEqual(Int64(3), Store.Get(0).EndByte, 'mapped end byte');
    CheckEqual(Int64(8), Store.Get(3).StartByte, 'zero-width start byte');
    CheckEqual(Int64(8), Store.Get(3).EndByte, 'zero-width end byte');

    CheckTrue(Store.LineSign(kUri, 0, Sev), 'line0 has sign');
    CheckEqual(Int64(Ord(edsError)), Int64(Ord(Sev)),
      'line0 sign picks error');
    CheckTrue(Store.LineSign(kUri, 1, Sev), 'line1 has sign');
    CheckEqual(Int64(Ord(edsHint)), Int64(Ord(Sev)),
      'line1 sign picks hint');
    CheckFalse(Store.LineSign(kUri, 2, Sev), 'line2 has no sign');
    CheckFalse(Store.LineSign('file:///none.pas', 0, Sev),
      'unknown uri has no sign');

    N := Store.LineSpansInto(kUri, 0, 6, Spans);
    CheckEqual(3, N, 'line0 three spans');
    CheckEqual(Int64(1), Spans[0].StartByte, 'span0 start');
    CheckEqual(Int64(3), Spans[0].EndByte, 'span0 end');
    CheckEqual(Int64(Ord(edsError)), Int64(Ord(Spans[0].Severity)),
      'span0 error');
    CheckEqual(Int64(3), Spans[1].StartByte, 'span1 start');
    CheckEqual(Int64(Ord(edsWarning)), Int64(Ord(Spans[1].Severity)),
      'span1 warning');
    CheckEqual(Int64(5), Spans[2].StartByte, 'span2 start');
    CheckEqual(Int64(6), Spans[2].EndByte, 'span2 end');

    N := Store.LineSpansInto(kUri, 7, 11, Spans);
    CheckEqual(1, N, 'line1 one span');
    CheckEqual(Int64(8), Spans[0].StartByte, 'zero-width expanded start');
    CheckEqual(Int64(9), Spans[0].EndByte, 'zero-width expanded end');
    CheckEqual(Int64(Ord(edsHint)), Int64(Ord(Spans[0].Severity)),
      'span hint');

    CheckFalse(Store2.ApplyPublishEx(kOther, kUri, @Res.Resolve),
      'uri filter rejects other file');
    CheckEqual(0, Store2.Count, 'uri filter keeps store empty');
    CheckFalse(LCapped.ApplyPublishEx(kOther, kUri, @Res.Resolve),
      'uri filter rejects on capped store');
    CheckEqual(Int64(0), LCapped.Dropped,
      'uri filter has no dropped side effect');
    CheckTrue(Store2.ApplyPublishEx(kMerge, kUri, @Res.Resolve),
      'merge publish applies');
    N := Store2.LineSpansInto(kUri, 0, 6, Spans);
    CheckEqual(1, N, 'adjacent same-severity spans merge');
    CheckEqual(Int64(0), Spans[0].StartByte, 'merged start');
    CheckEqual(Int64(2), Spans[0].EndByte, 'merged end');
  finally
    LCapped.Free;
    Store2.Free;
    Store.Free;
    Res.Free;
    Buf.Free;
  end;
end;

procedure TestOversizedPosition;
const
  { 2^32 在 Integer 截断下会变成 0：若不钳制，行号会被静默映射到第 0 行。 }
  kHuge = '{"uri":"' + kUriA + '","diagnostics":['
    + '{"range":{"start":{"line":4294967296,"character":4294967296},'
    + '"end":{"line":4294967296,"character":4294967297}},'
    + '"severity":1,"message":"huge"}]}';
var
  Buf: TTextBuffer;
  Store: TEditorDiagnosticStore;
  D: TEditorDiagnostic;
begin
  Buf := MakeBuf(kText);
  Store := TEditorDiagnosticStore.Create;
  try
    CheckTrue(Store.ApplyPublish(kHuge, Buf), 'oversized publish applies');
    CheckEqual(1, Store.Count, 'oversized one diagnostic');
    D := Store.Get(0);
    { 越界坐标必须钳到文末字节，绝不因 Int64->Integer 截断落到第 0 行。 }
    CheckEqual(Int64(18), D.StartByte, 'huge line clamps to EOF start byte');
    CheckEqual(Int64(18), D.EndByte, 'huge line clamps to EOF end byte');
    CheckEqual(Int64(0), Store.Dropped, 'oversized not dropped');
  finally
    Store.Free;
    Buf.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('editor.diagnostics');
  T.Test('diagnostic byte position (T6.2)', @TestBytePosition);
  T.Test('diagnostic severity (T6.2)', @TestSeverity);
  T.Test('diagnostic apply publish (T6.2)', @TestApplyPublish);
  T.Test('diagnostic replace/clear/files (T6.2)', @TestReplaceClearAndFiles);
  T.Test('diagnostic malformed keeps data (T6.2)', @TestMalformedKeepsData);
  T.Test('diagnostic cap/many (T6.2)', @TestCapAndMany);
  T.Test('diagnostic sign/spans/resolver (T6.2)', @TestSignSpansAndResolver);
  T.Test('diagnostic oversized position clamps (audit L0#3)', @TestOversizedPosition);
  if not T.Run then
    Halt(1);
end.
