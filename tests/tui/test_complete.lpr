program test_complete;

{ M13 S33 — 主输入框智能补全纯函数层门测（docs/plans/tui-autocomplete.md）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tui.complete,
  code888.tui.session.picker,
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

{ T5 F1 @文件词召回：token→ckFile；前缀命中；子串兜底；写出保留基 }
procedure TestAtFileRecall;
var
  K: TCompletionKind;
  S, L: Integer;
  Files: array of string;
  R: TCompletionEntryArray;
  NT: string;
  NC: Integer;
  E: TCompletionEntry;
  B: TSessionCompletionBox;
begin
  TuiCompletionToken('@re', 3, K, S, L);
  CheckTrue(K = ckFile, 'at-file token kind');
  CheckTrue((S = 1) and (L = 3), 'at-file range');

  TuiCompletionToken('see @re', 7, K, S, L);
  CheckTrue(K = ckFile, 'mid-text at-file kind');
  CheckTrue((S = 5) and (L = 3), 'mid-text at-file range');

  SetLength(Files, 3);
  Files[0] := 'readme.md';
  Files[1] := 'src/main.pas';
  Files[2] := 'docs/guide.md';

  R := TuiCompletionBuild(ckFile, 're', EmptyCmds, EmptyDirs, EmptySess, Files);
  CheckTrue(System.Length(R) = 1, 'prefix re hits readme only');
  CheckEqual('readme.md', R[0].Text, 'file text');
  CheckTrue(R[0].Source = csFile, 'file source');
  CheckEqual('file', R[0].Detail, 'file detail');

  R := TuiCompletionBuild(ckFile, 'dm', EmptyCmds, EmptyDirs, EmptySess, Files);
  CheckTrue(System.Length(R) = 1, 'substring dm fallback');
  CheckEqual('readme.md', R[0].Text, 'substring file text');
  CheckTrue(R[0].Source = csFile, 'substring file source');

  E.Source := csFile;
  E.Text := 'readme.md';
  E.Detail := 'file';
  TuiCompletionApply('see @docs/re', 5, 8, E, NT, NC);
  CheckEqual('see @docs/readme.md', NT, 'file apply keeps base');
  CheckEqual(19, NC, 'file caret after entry');

  TuiCompletionBoxInit(B);
  B.FileNames := Files;
  TuiCompletionBoxRebuild(B, 'see @re', False);
  CheckTrue(B.Open, 'rebuild opens for at-file');
  CheckEqual('readme.md', B.Entries[0].Text, 'rebuild file text');
end;

{ T5 F1 单字符 @ 零噪音：token→ckNone；面板不开 }
procedure TestAtSingleQuiet;
var
  K: TCompletionKind;
  S, L: Integer;
  B: TSessionCompletionBox;
begin
  TuiCompletionToken('@', 1, K, S, L);
  CheckTrue(K = ckNone, 'single at quiet');
  CheckTrue((S = 1) and (L = 1), 'single at range');

  TuiCompletionToken('see @', 5, K, S, L);
  CheckTrue(K = ckNone, 'mid-text single at quiet');

  TuiCompletionBoxInit(B);
  TuiCompletionBoxRebuild(B, '@', False);
  CheckTrue(not B.Open, 'single at no popup');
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

{ T5 收尾 file-picker-filter-preview：过滤/单组/display 跟随复用/meta 非空/可视 6 }
procedure TestFilePickerFilterPreview;
var
  Files: array of string;
  Idx, Groups: TSessionPickerIndexArray;
  Total, SelRow: Integer;
  LI: Integer;
begin
  SetLength(Files, 4);
  Files[0] := 'readme.md';
  Files[1] := 'src/main.pas';
  Files[2] := 'src/util.pas';
  Files[3] := 'docs/guide.md';

  Idx := TuiFilePickerFilteredIndices(Files, '');
  CheckTrue(System.Length(Idx) = 4, 'empty filter all files');
  CheckTrue((Idx[0] = 0) and (Idx[3] = 3), 'empty filter identity');

  Idx := TuiFilePickerFilteredIndices(Files, 'src');
  CheckTrue(System.Length(Idx) = 2, 'src hits two paths');
  CheckTrue((Idx[0] = 1) and (Idx[1] = 2), 'src mapping');

  Idx := TuiFilePickerFilteredIndices(Files, 'dm');
  CheckTrue(System.Length(Idx) = 1, 'substring dm fallback');
  CheckTrue(Idx[0] = 0, 'dm maps readme');

  Idx := TuiFilePickerFilteredIndices(Files, 'zz');
  CheckTrue(System.Length(Idx) = 0, 'no hit empty');

  { 分组单组 + display 复用（全 0 组数组进 TuiPickerDisplayModel） }
  Idx := TuiFilePickerFilteredIndices(Files, 'src');
  Groups := TuiFilePickerGroups(System.Length(Idx));
  CheckTrue(System.Length(Groups) = 2, 'groups same length');
  for LI := 0 to System.Length(Groups) - 1 do
    CheckTrue(Groups[LI] = 0, 'single group all zero');
  TuiPickerDisplayModel(Groups, 1, Total, SelRow);
  CheckTrue(Total = 3, 'one header + two rows');
  CheckTrue(SelRow = 2, 'sel row follows');

  { 可视 6：常量口径 + ClampTop 6 窗钳制 }
  CheckTrue(kFilePickerVisRows = 6, 'visible rows 6 (grok MAX_VISIBLE_ROWS)');
  CheckTrue(TuiPickerClampTop(0, 20, kFilePickerVisRows) = 0, 'top stays');
  CheckTrue(TuiPickerClampTop(99, 20, kFilePickerVisRows) = 14, 'top clamps 6-window');

  { 行文本复用：标题 = 全路径（空标题回落）；meta = 目录前缀非空 }
  CheckEqual('src/main.pas',
    TuiPickerDisplayTitle('', 'src/main.pas'), 'row title full path');
  CheckEqual('src', TuiFilePickerMetaText('src/main.pas'), 'meta dir prefix');
  CheckEqual('docs', TuiFilePickerMetaText('docs/guide.md'), 'meta docs');
  CheckEqual('', TuiFilePickerMetaText('readme.md'), 'bare name no meta');
end;

{ T5 收尾 file-nonblock-ready：2000 条目 filter 正确性 + ckFile 就绪同步重建 Open；
  耗时不断言（bench 覆盖）；防抖 50ms 语义经 TuiCompletionSubstringReady 既有门保持 }
procedure TestFileNonblockReady;
var
  Files: array of string;
  Idx: TSessionPickerIndexArray;
  B: TSessionCompletionBox;
  LI: Integer;
begin
  SetLength(Files, 2000);
  for LI := 0 to 1999 do
  begin
    if LI mod 2 = 0 then
      Files[LI] := 'document_' + IntToStr(LI) + '.md'
    else
      Files[LI] := 'random_' + IntToStr(LI) + '.txt';
  end;
  Idx := TuiFilePickerFilteredIndices(Files, 'document_');
  CheckTrue(System.Length(Idx) = 1000, '2000 files filter 1000 hits');
  CheckTrue((Idx[0] = 0) and (Idx[999] = 1998), 'mapping keeps order');

  TuiCompletionBoxInit(B);
  B.FileNames := Files;
  TuiCompletionBoxRebuild(B, 'see @document_', False);
  CheckTrue(B.Open, 'rebuild opens when FileNames ready');
  CheckEqual('document_0.md', B.Entries[0].Text, 'rebuild first hit');

  CheckTrue(TuiCompletionSubstringReady(0, 1000, 1050),
    'debounce 50ms gate kept');
  CheckTrue(not TuiCompletionSubstringReady(0, 1000, 1049),
    'debounce 49ms still deferred');
end;

{ G21 后台 glob 非阻塞：注入侧后台两态机 + channel/poll（fake clock/注入延迟驱动真实函数） }
procedure TestBgFileNonblock;
var
  B: TSessionCompletionBox;
  Files: array of string;
  LI: Integer;
begin
  TuiCompletionBoxInit(B);
  CheckTrue(not B.FilePending, 'init idle');
  CheckTrue(not TuiCompletionBoxFileNeedsFetch(B), 'init no fetch');
  TuiCompletionBoxRebuild(B, 'see @re', False);
  CheckTrue(B.FilePending, 'first miss queues bg glob');
  CheckTrue(TuiCompletionBoxFileNeedsFetch(B), 'needs fetch O(1)');
  CheckTrue(not B.Open, 'pending nonblock closed');
  CheckTrue(System.Length(B.Entries) = 0, 'pending no filter work');

  CheckTrue(not TuiCompletionFilePoll(B, Files, False), 'not-ready poll miss');
  CheckTrue(B.FilePending, 'still pending after miss');
  CheckTrue(not B.Open, 'still closed');

  TuiCompletionBoxFileMarkSent(B);
  CheckTrue(not TuiCompletionBoxFileNeedsFetch(B), 'sent coalesces');
  TuiCompletionBoxRebuild(B, 'see @re', False);
  CheckTrue(B.FilePending, 'sent still pending');
  CheckTrue(System.Length(B.Entries) = 0, 'sent still nonblock');

  SetLength(Files, 2000);
  for LI := 0 to 1999 do
    if LI mod 2 = 0 then
      Files[LI] := 'document_' + IntToStr(LI) + '.md'
    else
      Files[LI] := 'random_' + IntToStr(LI) + '.txt';
  CheckTrue(TuiCompletionFilePoll(B, Files, True), 'ready poll takes');
  CheckTrue(not B.FilePending, 'poll clears pending');
  CheckTrue(not TuiCompletionBoxFileNeedsFetch(B), 'loaded no refetch');
  TuiCompletionBoxRebuild(B, 'see @document_', False);
  CheckTrue(B.Open, 'rebuild opens after bg ready');
  CheckEqual('document_0.md', B.Entries[0].Text, 'bg first hit');

  CheckTrue(not TuiCompletionSubstringReady(0, 1000, 1049), '49ms deferred kept');
  CheckTrue(TuiCompletionSubstringReady(0, 1000, 1050), '50ms fires kept');

  TuiCompletionBoxInit(B);
  TuiCompletionBoxRebuild(B, 'see @re', False);
  CheckTrue(B.FilePending, 'empty-load first queues');
  SetLength(Files, 0);
  TuiCompletionBoxSetFiles(B, Files);
  CheckTrue(not B.FilePending, 'empty load clears pending');
  CheckTrue(not TuiCompletionBoxFileNeedsFetch(B), 'empty loaded no refetch loop');
  TuiCompletionBoxRebuild(B, 'see @re', False);
  CheckTrue(not B.Open, 'empty loaded stays closed');
  CheckTrue(not B.FilePending, 'empty loaded never requeues');
end;

{ G21 文件小写列缓存纯构造（复用会话 picker，不复制） }
procedure TestFilePickerBuildLowerFiles;
var
  Files: array of string;
  Lower: array of string;
begin
  SetLength(Files, 3);
  Files[0] := 'ReadMe.MD';
  Files[1] := 'Src/Main.PAS';
  Files[2] := 'docs/Guide.md';
  Lower := TuiFilePickerBuildLowerFiles(Files);
  CheckTrue(System.Length(Lower) = 3, 'lower keeps length');
  CheckEqual('readme.md', Lower[0], 'lower row 0');
  CheckEqual('src/main.pas', Lower[1], 'lower row 1');
  CheckEqual('docs/guide.md', Lower[2], 'lower row 2');
end;

{ G21 文件预览行数上限（缺省 6 行对齐 grok MAX_VISIBLE_ROWS） }
procedure TestFilePickerPreviewCap;
begin
  CheckEqual(0, TuiFilePickerPreviewCap(0), 'cap 0');
  CheckEqual(3, TuiFilePickerPreviewCap(3), 'cap 3');
  CheckEqual(6, TuiFilePickerPreviewCap(6), 'cap 6');
  CheckEqual(6, TuiFilePickerPreviewCap(7), 'cap 7 clamps');
  CheckEqual(6, TuiFilePickerPreviewCap(2000), 'cap 2000 clamps');
  CheckTrue(kFilePickerVisRows = 6, 'cap aligns grok MAX_VISIBLE_ROWS');
end;

{ G22 最小 roster + 密度（驱动真实函数；先红后绿） }
procedure TestRosterFilterGroupsTitleCap;
var
  Ids: array of string;
  Idx, Grp: TSessionPickerIndexArray;
begin
  SetLength(Ids, 3);
  Ids[0] := 's-one';
  Ids[1] := 's-two';
  Ids[2] := 'x-old';
  Idx := TuiRosterFilteredIndices(Ids, 's-');
  CheckEqual(2, System.Length(Idx), 'roster filter keeps 2');
  Grp := TuiRosterGroups(System.Length(Idx));
  CheckEqual(System.Length(Idx), System.Length(Grp), 'roster groups same length');
  CheckEqual(' roster [2] ', TuiRosterTitle(2), 'roster title shape');
  CheckEqual(6, TuiRosterPreviewCap(99), 'roster cap clamps 6');
end;

procedure TestWorkbenchDensityDefault;
begin
  CheckEqual(6, WorkbenchDensityChrome(wdComfortable), 'comfortable chrome 6');
  CheckEqual(1, WorkbenchDensityPad(wdComfortable), 'comfortable pad 1');
  CheckEqual(0, WorkbenchDensityPad(wdCompact), 'compact pad 0');
  CheckEqual(0, WorkbenchDensityPad(wdMinimal), 'minimal pad 0');
  CheckTrue(WorkbenchDensityInnerW(60, wdCompact) >
    WorkbenchDensityInnerW(60, wdComfortable), 'compact removes margins');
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
  T.Test('at-file recall (T5 F1)', @TestAtFileRecall);
  T.Test('at single quiet (T5 F1)', @TestAtSingleQuiet);
  T.Test('throttle gate (t06)', @TestThrottleGate);
  T.Test('throttled path build (t06)', @TestThrottledPath);
  T.Test('2000 entries <=30ms (t06)', @TestPerf2000);
  T.Test('file-picker-filter-preview', @TestFilePickerFilterPreview);
  T.Test('file-nonblock-ready', @TestFileNonblockReady);
  T.Test('bg-file-nonblock (G21)', @TestBgFileNonblock);
  T.Test('file-picker-lower (G21)', @TestFilePickerBuildLowerFiles);
  T.Test('file-preview-cap (G21)', @TestFilePickerPreviewCap);
  T.Test('roster-filter-groups-title-cap (G22)', @TestRosterFilterGroupsTitleCap);
  T.Test('workbench-density-default (G22)', @TestWorkbenchDensityDefault);
  if not T.Run then
    Halt(1);
end.