program test_editor_ai_context;

{**
 * T7.2 L1 — 选区 ask-agent 上下文打包门测（纯函数，零 IO / 零 provider）。
 * 8 腿：三动作映射 / 打包字段完整 / 空选区拒绝 / 超限拒绝 /
 * 非法范围拒绝 / 非法动作拒绝 / fence 注入防护 / 结果帽。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.ai.context;

function Ctx(AAction: TEditorAiAction; const AText: string;
  AStart, AEnd: Integer): TEditorAiContext;
begin
  Result.Path := '/w/a.pas';
  Result.Lang := 'Pascal';
  Result.StartLine := AStart;
  Result.EndLine := AEnd;
  Result.SelectedText := AText;
  Result.Action := AAction;
end;

procedure TestActions;
begin
  CheckEqual(Int64(Ord(eaaExplain)),
    Int64(Ord(EditorAiActionOf(kEditorAiExplain))), 'explain action');
  CheckEqual(Int64(Ord(eaaTest)),
    Int64(Ord(EditorAiActionOf(kEditorAiTest))), 'test action');
  CheckEqual(Int64(Ord(eaaRewrite)),
    Int64(Ord(EditorAiActionOf(kEditorAiRewrite))), 'rewrite action');
  CheckEqual(Int64(Ord(eaaNone)),
    Int64(Ord(EditorAiActionOf('/quit'))), 'unknown action');
  CheckTrue(EditorAiActionInstruction(eaaExplain) <> '', 'explain instr');
  CheckTrue(EditorAiActionInstruction(eaaTest) <> '', 'test instr');
  CheckTrue(EditorAiActionInstruction(eaaRewrite) <> '', 'rewrite instr');
  CheckEqual('', EditorAiActionInstruction(eaaNone), 'none has no instr');
end;

procedure TestBuildFields;
var
  R: string;
begin
  CheckTrue(EditorAiBuildContext(
    Ctx(eaaExplain, 'begin WriteLn(1); end;', 4, 4), R), 'build ok');
  CheckTrue(Pos('/w/a.pas', R) > 0, 'path in context');
  CheckTrue(Pos('Pascal', R) > 0, 'lang in context');
  CheckTrue(Pos('第 5 行 - 第 5 行', R) > 0, '0-based -> 1-based range');
  CheckTrue(Pos('解释选中代码', R) > 0, 'action title');
  CheckTrue(Pos('begin WriteLn(1); end;', R) > 0, 'selection text');
  CheckTrue(Pos('[编辑器选区上下文]', R) > 0, 'structured header');
end;

procedure TestEmptySelection;
var
  R: string;
  C: TEditorAiContext;
begin
  CheckFalse(EditorAiBuildContext(Ctx(eaaExplain, '', 0, 0), R),
    'empty selection rejected');
  CheckEqual('', R, 'no payload on reject');
  C := Ctx(eaaExplain, 'x', 0, 0);
  C.Path := '';
  CheckFalse(EditorAiBuildContext(C, R), 'empty path rejected');
end;

procedure TestOverCap;
var
  R, S: string;
begin
  System.SetLength(S, kEditorAiMaxSelectionBytes + 1);
  FillChar(S[1], System.Length(S), Ord('a'));
  CheckFalse(EditorAiBuildContext(Ctx(eaaExplain, S, 0, 0), R),
    'over-cap selection rejected');
  CheckEqual('', R, 'no payload on over-cap');
end;

procedure TestBadRange;
var
  R: string;
begin
  CheckFalse(EditorAiBuildContext(Ctx(eaaExplain, 'x', -1, 0), R),
    'negative start rejected');
  CheckFalse(EditorAiBuildContext(Ctx(eaaExplain, 'x', 5, 2), R),
    'end before start rejected');
end;

procedure TestBadAction;
var
  R: string;
begin
  CheckFalse(EditorAiBuildContext(Ctx(eaaNone, 'x', 0, 0), R),
    'none action rejected');
end;

procedure TestFenceInjection;
var
  R, F, LInner: string;
begin
  { 选区含 ``` 时降级 ~~~，不得提前闭合上下文。 }
  F := EditorAiFence('a'#10'```'#10'b');
  CheckTrue(Pos('~~~', F) > 0, 'downgrade to tilde fence');
  CheckTrue(Pos('```'#10'a', F) = 0, 'no backtick fence wrapper');
  { 含两种 fence 时打断选区内**所有** ~~~ 序列（不只是第一个）。
    精确剥去 "~~~"#10 头与 #10"~~~" 尾，只检查内部。 }
  F := EditorAiFence('~~~ and ``` and ~~~');
  LInner := System.Copy(F, 5, System.Length(F) - 8);
  CheckEqual(0, System.Pos('~~~', LInner), 'all inner tilde runs broken');
  CheckTrue(Pos('~~ ~', F) > 0, 'tilde run broken');
  { 纯 ``` 文本走反引号 fence 快路径，不改内容。 }
  F := EditorAiFence('a'#10'b');
  CheckTrue(Pos('```'#10'a'#10'b'#10'```', F) > 0,
    'backtick fence for clean text');
  { 打包结果仍含原始代码（可含换行）。 }
  CheckTrue(EditorAiBuildContext(Ctx(eaaTest, 'a'#10'```'#10'b', 0, 2), R),
    'build with fences ok');
  CheckTrue(Pos('a'#10'```'#10'b', R) > 0, 'selection preserved');
end;

procedure TestResultCap;
var
  R, S: string;
  C: TEditorAiContext;
begin
  { 选区恰在帽内但语言/路径极长时，结果帽仍生效（不静默超发）。 }
  System.SetLength(S, 1024);
  FillChar(S[1], System.Length(S), Ord('z'));
  C := Ctx(eaaExplain, S, 0, 0);
  System.SetLength(C.Lang, kEditorAiMaxResultBytes);
  FillChar(C.Lang[1], System.Length(C.Lang), Ord('L'));
  CheckFalse(EditorAiBuildContext(C, R), 'result over cap rejected');
end;

procedure TestExtractPatch;
const
  kPatch = '--- a/w/a.pas'#10'+++ b/w/a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10'-aaa'#10'+AAA'#10;
var
  S: string;
begin
  { T7.1 L1：agent 回复里的 fenced 代码块 → patch 文本（闭环消费端）。 }
  CheckTrue(EditorAiExtractPatch(
    '理由：简化命名。'#10#10'```diff'#10 + kPatch + '```'#10#10'以上。', S),
    'diff fenced block extracted');
  CheckEqual(kPatch, S, 'diff block content exact (trailing LF trimmed)');
  CheckTrue(EditorAiExtractPatch('```'#10 + kPatch + '```', S),
    'bare fence extracted');
  CheckEqual(kPatch, S, 'bare fence content');
  CheckTrue(EditorAiExtractPatch('~~~'#10 + kPatch + '~~~', S),
    'tilde fence extracted');
  { CRLF 回复：块内文本按 LF 归一，内容不丢 }
  CheckTrue(EditorAiExtractPatch(
    'x'#13#10'```patch'#13#10'--- a/x'#13#10'+++ b/x'#13#10 +
    '@@ -1,1 +1,1 @@'#13#10'-a'#13#10'+b'#13#10'```'#13#10, S),
    'crlf fenced block extracted');
  CheckEqual('--- a/x'#10'+++ b/x'#10'@@ -1,1 +1,1 @@'#10'-a'#10'+b'#10, S,
    'crlf reply normalized to LF content');
  { fail-soft：无块 / 未闭合 / 空块 / 混形闭合不认 }
  CheckFalse(EditorAiExtractPatch('只是解释，没有补丁', S), 'no block rejected');
  CheckEqual('', S, 'no block clears out');
  CheckFalse(EditorAiExtractPatch('```'#10 + kPatch, S), 'unterminated rejected');
  CheckFalse(EditorAiExtractPatch('```'#10'```', S), 'empty block rejected');
  CheckFalse(EditorAiExtractPatch('```'#10 + kPatch + '~~~', S),
    'mixed fence close rejected');
  { 正文中出现的 ``` 不成行，不该被误当 fence }
  CheckFalse(EditorAiExtractPatch('这句话含 ``` 但不在行首，也没有闭合', S),
    'inline backticks not a fence');
end;

procedure TestDiagContextT73;
var
  C: TEditorAiDiagContext;
  S: string;
begin
  { T7.3：诊断 → agent 请求（解释 / 修复 patch）。 }
  C.Path := '/w/a.pas';
  C.Lang := 'Pascal';
  C.Line := 11;
  C.Character := 4;
  C.Severity := 'error';
  C.Source := 'fpc';
  C.Code := 'E2003';
  C.Message := 'Identifier not found: foo';
  C.LineText := '  x := foo + 1;';
  C.Fix := False;
  CheckTrue(EditorAiBuildDiagContext(C, S), 'diag explain built');
  CheckTrue(Pos('请求解释', S) > 0, 'explain header');
  CheckTrue(Pos('第 12 行 第 5 列', S) > 0, '1-based position');
  CheckTrue(Pos('严重度: error', S) > 0, 'severity');
  CheckTrue(Pos('来源: fpc', S) > 0, 'source');
  CheckTrue(Pos('代码: E2003', S) > 0, 'code');
  CheckTrue(Pos('Identifier not found: foo', S) > 0, 'message');
  CheckTrue(Pos('x := foo + 1', S) > 0, 'related line');
  CheckTrue(Pos('unified patch', S) = 0, 'explain does not demand patch');
  CheckTrue(System.Length(S) <= kEditorAiMaxResultBytes, 'under result cap');

  C.Fix := True;
  CheckTrue(EditorAiBuildDiagContext(C, S), 'diag fix built');
  CheckTrue(Pos('请求修复', S) > 0, 'fix header');
  CheckTrue(Pos('unified patch', S) > 0, 'fix asks for patch');
  CheckTrue(Pos('```diff', S) > 0, 'fix names diff fence');

  { fence 注入防护：诊断消息内含 ``` 时降级 ~~~，不提前闭合 }
  C.Message := 'bad ``` injection';
  C.LineText := 'x := 1; ``` more';
  C.Fix := True;
  CheckTrue(EditorAiBuildDiagContext(C, S), 'injection-safe build');
  CheckTrue(Pos('~~~', S) > 0, 'fence downgraded to tilde');
  CheckTrue(Pos('bad ``` injection', S) > 0, 'original message kept');

  { fail-soft：空路径 / 空消息 / 超帽 }
  C.Path := '';
  CheckFalse(EditorAiBuildDiagContext(C, S), 'empty path rejected');
  CheckEqual('', S, 'empty path clears out');
  C.Path := '/w/a.pas';
  C.Message := '';
  CheckFalse(EditorAiBuildDiagContext(C, S), 'empty message rejected');
  C.Message := 'ok';
  System.SetLength(C.LineText, kEditorAiMaxSelectionBytes + 1);
  CheckFalse(EditorAiBuildDiagContext(C, S), 'over cap rejected');
end;

procedure TestExtractPatchLargeAndLossless;
var
  LReply, LExpected, S, LLine: string;
  I: Integer;
begin
  { 复审不变量：大块（200 行 + 内嵌空行 + CRLF + 非 ASCII）逐字节保真。
    这是把「为提速而丢空行/改 CR/截断多字节」挡在门外的语义基线；
    旧逐字符拼接 O(n^2) 与新预分配 Copy 实现都必须逐字节一致。 }
  LReply := '前言'#10#10'```diff'#10;
  LExpected := '';
  for I := 1 to 200 do
  begin
    if I mod 17 = 0 then
      LLine := ''                              { 块内空行必须保留 }
    else if I mod 5 = 0 then
      LLine := '-old 行 ' + IntToStr(I) + ' 中文'   { 多字节不得截断 }
    else
      LLine := '+new line ' + IntToStr(I);
    LReply := LReply + LLine + #13#10;          { CRLF 回复 }
    LExpected := LExpected + LLine + #10;        { 输出归一为 LF }
  end;
  LReply := LReply + '```'#10'尾声';
  CheckTrue(EditorAiExtractPatch(LReply, S), 'large fenced block extracted');
  CheckEqual(LExpected, S, 'large block lossless (blank lines / CRLF / UTF-8)');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui.editor.ai.context');
  T.Test('action mapping (T7.2 L1)', @TestActions);
  T.Test('build context fields (T7.2 L1)', @TestBuildFields);
  T.Test('empty selection rejected (T7.2 L1)', @TestEmptySelection);
  T.Test('over cap rejected (T7.2 L1)', @TestOverCap);
  T.Test('bad range rejected (T7.2 L1)', @TestBadRange);
  T.Test('bad action rejected (T7.2 L1)', @TestBadAction);
  T.Test('fence injection guarded (T7.2 L1)', @TestFenceInjection);
  T.Test('result cap (T7.2 L1)', @TestResultCap);
  T.Test('extract agent patch (T7.1 L1)', @TestExtractPatch);
  T.Test('extract large patch lossless (T7.1 复审)', @TestExtractPatchLargeAndLossless);
  T.Test('diagnostic context (T7.3)', @TestDiagContextT73);
  if not T.Run then
    Halt(1);
end.
