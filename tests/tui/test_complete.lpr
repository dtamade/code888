program test_complete;

{ M13 S33 — 主输入框智能补全纯函数层门测（docs/plans/tui-autocomplete.md）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.time,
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
  { t06 节流：前缀有命中时子串腿不再跟跑（deferred 至前缀零命中+防抖后） }
  CheckTrue(System.Length(R) = 2, 'prefix s only, substring deferred (t06)');
  CheckEqual('src/', R[0].Text, 'dir first with slash');
  CheckEqual('smoke.py', R[1].Text, 'file second');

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

{ t06 节流门：子串腿仅前缀零命中且防抖≥50ms后执行 }
procedure TestThrottleGate;
begin
  CheckTrue(not TuiCompletionSubstringReady(2, 0, 1000),
    'prefix hits suppress substring');
  CheckTrue(not TuiCompletionSubstringReady(0, 1000, 1000),
    'no idle yet -> deferred');
  CheckTrue(not TuiCompletionSubstringReady(0, 1000, 1049),
    '49ms < 50ms debounce -> deferred');
  CheckTrue(TuiCompletionSubstringReady(0, 1000, 1050),
    '50ms idle -> substring fires');
  CheckTrue(TuiCompletionSubstringReady(0, 1000, 2000),
    'long idle -> substring fires');
  CheckTrue(not TuiCompletionSubstringReady(0, 2000, 1000),
    'clock backoff never fires');
end;

{ t06 节流路径：前缀恒执行，子串按门控延迟 }
procedure TestThrottledPath;
var
  D: TDirEntryArray;
  R: TCompletionEntryArray;
begin
  SetLength(D, 3);
  D[0].Name := 'src';      D[0].IsDir := True;
  D[1].Name := 'smoke.py'; D[1].IsDir := False;
  D[2].Name := 'tests';    D[2].IsDir := True;

  R := TuiCompletionBuildPathThrottled('s', D, 1000, 1001);
  CheckTrue(System.Length(R) = 2, 'throttled prefix hits: no substring');
  CheckEqual('src/', R[0].Text, 'throttled prefix order');

  R := TuiCompletionBuildPathThrottled('e', D, 1000, 1001);
  CheckTrue(System.Length(R) = 0, 'throttled miss + debouncing: deferred');

  R := TuiCompletionBuildPathThrottled('e', D, 1000, 1050);
  CheckTrue(System.Length(R) = 2, 'throttled miss + 50ms: substring fires');
  CheckEqual('smoke.py', R[0].Text, 'substring order kept');
  CheckEqual('tests/', R[1].Text, 'substring dir');
end;

{ t06 性能：2000 条目 filter 'doc'（与 bench_tui 同分布）单次构建 ≤30ms }
procedure TestPerf2000;
const
  kMaxMs = 30;
var
  Dirs: TDirEntryArray;
  R: TCompletionEntryArray;
  LI: Integer;
  T0, T1: QWord;
begin
  SetLength(Dirs, 2000);
  for LI := 0 to 1999 do
  begin
    case LI mod 4 of
      0: Dirs[LI].Name := 'document_' + IntToStr(LI) + '.md';
      1: Dirs[LI].Name := 'Dockerfile.' + IntToStr(LI);
      2: Dirs[LI].Name := 'src/module_' + IntToStr(LI) + '.pas';
      else Dirs[LI].Name := 'random_file_' + IntToStr(LI) + '.txt';
    end;
    Dirs[LI].IsDir := (LI mod 7 = 0);
  end;
  { warmup：分支预测/内存稳定后计量，保证可复现 }
  R := TuiCompletionBuild(ckPath, 'doc', EmptyCmds, Dirs, EmptySess);
  CheckTrue(System.Length(R) = 64, '2000 doc capped at 64 slots');
  CheckTrue(System.Pos('document_0', R[0].Text) > 0, 'prefix leg first');
  T0 := GetTickCount64;
  R := TuiCompletionBuild(ckPath, 'doc', EmptyCmds, Dirs, EmptySess);
  T1 := GetTickCount64;
  CheckTrue(System.Length(R) = 64, 'measured build still capped');
  CheckTrue(T1 - T0 <= kMaxMs, '2000 entries single build <=30ms');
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
  T.Test('throttle gate (t06)', @TestThrottleGate);
  T.Test('throttled path build (t06)', @TestThrottledPath);
  T.Test('2000 entries <=30ms (t06)', @TestPerf2000);
  if not T.Run then
    Halt(1);
end.