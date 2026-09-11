program test_complete;

{ M13 S33 — 主输入框智能补全纯函数层门测（docs/plans/tui-autocomplete.md）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.text.conv,
  code888.tui.complete,
  code888.tui.slash;

var
  T: TTestSuite;
  EmptyDirs: TDirEntryArray;
  EmptyCmds: TuiCommandMetaArray;
  EmptySess: TSessionEntryArray;

{ token 切分：类型判定 + 字节范围 }
procedure TestToken;
var
  K: TCompletionKind;
  S, L: Integer;
begin
  TuiCompletionToken('', 0, K, S, L);
  CheckTrue(K = ckNone, 'empty text');

  TuiCompletionToken('hello', 5, K, S, L);
  CheckTrue(K = ckSession, 'plain word is session-kind');
  CheckTrue((S = 1) and (L = 5), 'plain word range');

  TuiCompletionToken('/resu', 6, K, S, L);
  CheckTrue(K = ckCommand, 'leading slash is command');

  TuiCompletionToken('hi from /resu', 14, K, S, L);
  CheckTrue(K = ckPath, 'mid-text slash is path not command');
  CheckTrue((S = 9) and (L = 5), 'path token range');

  TuiCompletionToken('run /resume now', 14, K, S, L);
  CheckTrue(K = ckSession, 'mid-text slash not command');

  TuiCompletionToken('./src/foo', 10, K, S, L);
  CheckTrue(K = ckPath, 'relative path');

  TuiCompletionToken('../up', 6, K, S, L);
  CheckTrue(K = ckPath, 'parent path');

  TuiCompletionToken('~/cfg', 5, K, S, L);
  CheckTrue(K = ckPath, 'home path');

  TuiCompletionToken('open a/b/c', 10, K, S, L);
  CheckTrue(K = ckPath, 'embedded slash path');

  TuiCompletionToken('hello ', 6, K, S, L);
  CheckTrue(K = ckNone, 'trailing space no token');

  TuiCompletionToken('  /quit', 7, K, S, L);
  CheckTrue(K = ckCommand, 'leading spaces command');
  CheckTrue((S = 3) and (L = 5), 'indented command range');
end;

{ 命令候选：fuzzy 复用 + 表序 }
procedure TestBuildCommand;
var
  R: TCompletionEntryArray;
begin
  R := TuiCompletionBuild(ckCommand, 'st',
    TuiSlashCommands, EmptyDirs, EmptySess);
  CheckTrue(System.Length(R) = 1, 'st hits status only');
  CheckTrue(R[0].Source = csCommand, 'command source');
  CheckEqual('/status', R[0].Text, 'command text');

  R := TuiCompletionBuild(ckCommand, 'c',
    TuiSlashCommands, EmptyDirs, EmptySess);
  CheckTrue(System.Length(R) = 3, 'c hits continue/cancel/compact');
  CheckEqual('/continue', R[0].Text, 'table order preserved');
end;

{ 路径候选：前缀优先于子串；目录带尾部斜杠 }
procedure TestBuildPath;
var
  D: TDirEntryArray;
  R: TCompletionEntryArray;
begin
  SetLength(D, 3);
  D[0].Name := 'src';      D[0].IsDir := True;
  D[1].Name := 'smoke.py'; D[1].IsDir := False;
  D[2].Name := 'tests';    D[2].IsDir := True;

  R := TuiCompletionBuild(ckPath, 'sm', EmptyCmds, D, EmptySess);
  CheckTrue(System.Length(R) = 1, 'prefix sm');
  CheckEqual('smoke.py', R[0].Text, 'file text');
  CheckTrue(R[0].Detail = '', 'file no detail');

  R := TuiCompletionBuild(ckPath, 's', EmptyCmds, D, EmptySess);
  CheckTrue(System.Length(R) = 3, 'prefix s: src, smoke.py + substring tests');
  CheckEqual('src/', R[0].Text, 'dir first with slash');
  CheckEqual('smoke.py', R[1].Text, 'file second');
  CheckEqual('tests/', R[2].Text, 'substring dir after prefixes');

  R := TuiCompletionBuild(ckPath, 'e', EmptyCmds, D, EmptySess);
  CheckTrue(System.Length(R) = 2, 'substring e: smoke.py, tests');
  CheckEqual('smoke.py', R[0].Text, 'earlier dir first');
  CheckEqual('tests/', R[1].Text, 'substring dir');

  R := TuiCompletionBuild(ckPath, 'tes', EmptyCmds, D, EmptySess);
  CheckTrue(System.Length(R) = 1, 'prefix tes: tests');
  CheckEqual('tests/', R[0].Text, 'dir');

  R := TuiCompletionBuild(ckPath, '', EmptyCmds, D, EmptySess);
  CheckTrue(System.Length(R) = 3, 'empty filter all');
end;

{ 会话候选：Id/Title 前缀命中 }
procedure TestBuildSession;
var
  SS: TSessionEntryArray;
  R: TCompletionEntryArray;
begin
  SetLength(SS, 2);
  SS[0].Id := 's-20260811-001'; SS[0].Title := 'hi from smoke';
  SS[0].MsgCount := 2; SS[0].UpdatedAt := '2026-08-11';
  SS[1].Id := 's-20260810-002'; SS[1].Title := 'other';

  R := TuiCompletionBuild(ckSession, 'hi', EmptyCmds, EmptyDirs, SS);
  CheckTrue(System.Length(R) = 1, 'title prefix hit');
  CheckTrue(R[0].Source = csSession, 'session source');
  CheckEqual('s-20260811-001 ', R[0].Text, 'id text with trailing space');

  R := TuiCompletionBuild(ckSession, 's-2', EmptyCmds, EmptyDirs, SS);
  CheckTrue(System.Length(R) = 2, 'id prefix hits both');

  R := TuiCompletionBuild(ckSession, 'zz', EmptyCmds, EmptyDirs, SS);
  CheckTrue(System.Length(R) = 0, 'no hit');
end;

{ S34: ckSession 分支并入内置提示词候选（1 字意图词也可命中） }
procedure TestBuildPrompt;
var
  R: TCompletionEntryArray;
  LI: Integer;
  LHit: Boolean;
begin
  { 1 字 CJK「行」→ refactor 提示 }
  R := TuiCompletionBuild(ckSession, '行', EmptyCmds, EmptyDirs, EmptySess);
  CheckTrue(System.Length(R) > 0, '行 hits builtin prompts');
  LHit := False;
  for LI := 0 to High(R) do
    if (R[LI].Source = csPrompt) and (System.Pos('重构', R[LI].Text) > 0) then
      LHit := True;
  CheckTrue(LHit, '行 -> refactor prompt merged');

  { en 关键词（3 字以上词 + 无会话时） }
  R := TuiCompletionBuild(ckSession, 'expl', EmptyCmds, EmptyDirs, EmptySess);
  LHit := False;
  for LI := 0 to High(R) do
    if (R[LI].Source = csPrompt) and
      (System.Pos('Explain', R[LI].Text) > 0) then
      LHit := True;
  CheckTrue(LHit, 'expl -> explain prompt (en)');

  { 无命中：空 }
  R := TuiCompletionBuild(ckSession, 'zzzz', EmptyCmds, EmptyDirs, EmptySess);
  CheckTrue(System.Length(R) = 0, 'no prompt hit -> empty');
end;

{ 输出有界：200 命中只取 64 槽（旧代码堆越界；前缀腿优先保留） }
procedure TestBuildPathBounded;
var
  R: TCompletionEntryArray;
  Dirs: TDirEntryArray;
  LI: Integer;
begin
  SetLength(Dirs, 200);
  for LI := 0 to 199 do
  begin
    Dirs[LI].Name := 'doc_file_' + IntToStr(LI) + '.md';
    Dirs[LI].IsDir := False;
  end;
  Dirs[0].Name := 'doc_prefix.md';
  R := TuiCompletionBuild(ckPath, 'doc', EmptyCmds, Dirs, EmptySess);
  CheckTrue(System.Length(R) = 64, 'capped at 64 slots');
  CheckTrue(System.Pos('doc_prefix', R[0].Text) > 0, 'prefix leg first');
end;

{ 补全写出：覆盖 token；caret 落在补全尾 }
procedure TestApply;
var
  NT: string;
  NC: Integer;
  E: TCompletionEntry;
begin
  E.Source := csPath;
  E.Text := 'smoke.py';

  TuiCompletionApply('run ./sm', 5, 4, E, NT, NC);
  CheckEqual('run ./smoke.py', NT, 'token replaced (base ./ kept)');
  CheckEqual(14, NC, 'caret after entry');

  TuiCompletionApply('', 1, 0, E, NT, NC);
  CheckEqual('smoke.py', NT, 'empty base');

  { 中文内容：边界收缩不破坏 UTF-8 }
  TuiCompletionApply('查看 ./s', 10, 3, E, NT, NC);
  CheckTrue(NT = '查看 ./smoke.py', 'cjk + path replaced');
end;

begin
  T := TTestSuite.Create('tui completion pure functions');
  T.Test('token split kinds', @TestToken);
  T.Test('command candidates', @TestBuildCommand);
  T.Test('path candidates', @TestBuildPath);
  T.Test('session candidates', @TestBuildSession);
  T.Test('prompt candidates merged (S34)', @TestBuildPrompt);
  T.Test('path output bounded', @TestBuildPathBounded);
  T.Test('apply overwrite', @TestApply);
  if not T.Run then
    Halt(1);
end.