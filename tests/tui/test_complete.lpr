program test_complete;

{ M13 S33 — 主输入框智能补全纯函数层门测（docs/plans/tui-autocomplete.md）。}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,   { 不变量门读源码 }
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tui.app,
  code888.tui.complete,
  code888.tui.filepane,
  code888.tui.session.completion,
  code888.tui.session.picker,
  code888.tui.slash,
  code888.tui.theme,
  code888.version;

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
  { T-24：表新增 /mcps（含 c），按表序 continue/cancel/mcps/compact；
    P2-163 增 /doctor（含 c），表序末位。 }
  CheckTrue(System.Length(R) = 5, 'c hits continue/cancel/mcps/compact/doctor');
  CheckEqual('/continue', R[0].Text, 'table order preserved');
  CheckEqual('/mcps', R[2].Text, 'mcps follows table order');
  CheckEqual('/doctor', R[4].Text, 'doctor follows table order');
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
  Total, SelRow: Integer;
begin
  SetLength(Ids, 3);
  Ids[0] := 's-one';
  Ids[1] := 's-two';
  Ids[2] := 'x-old';
  Idx := TuiRosterFilteredIndices(Ids, 's-');
  CheckEqual(2, System.Length(Idx), 'roster filter keeps 2');
  Grp := TuiRosterGroups(System.Length(Idx));
  CheckEqual(System.Length(Idx), System.Length(Grp), 'roster groups same length');
  CheckEqual(-1, Grp[0], 'roster flat sentinel');
  CheckEqual(-1, Grp[1], 'roster flat sentinel tail');
  { 平坦名册：显示模型不着组头，显示行号 = 选中下标 }
  TuiPickerDisplayModel(Grp, 1, Total, SelRow);
  CheckEqual(2, Total, 'roster flat total');
  CheckEqual(1, SelRow, 'roster flat sel row');
  CheckEqual(' roster [2] ', TuiRosterTitle(2), 'roster title shape');
  CheckEqual(' roster [2] filter=ab ', TuiRosterTitle(2, 'ab'),
    'roster title carries filter');
  CheckEqual('(no sessions yet)', TuiRosterEmptyText(0, ''),
    'roster empty text');
  CheckEqual('(no matches)', TuiRosterEmptyText(0, 'x'),
    'roster filter miss text');
  CheckEqual('(no matches)', TuiRosterEmptyText(2, 'x'),
    'roster filter miss with metas');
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

{ FM-C file-sort-group-hidden：目录恒前 + 组内 CompareText 序 +
  顶层分组首现编号 + 隐藏开关 }
procedure TestFileSortGroupHidden;
var
  Names: array of string;
  IsDir: array of Boolean;
  Idx, Grp, Vis: TFileIndexArray;
begin
  SetLength(Names, 6);
  Names[0] := 'README.md';   Names[1] := 'src';    Names[2] := 'docs';
  Names[3] := 'apple.txt';   Names[4] := 'Zebra.md'; Names[5] := '.hidden';
  SetLength(IsDir, 6);
  IsDir[0] := False; IsDir[1] := True;  IsDir[2] := True;
  IsDir[3] := False; IsDir[4] := False; IsDir[5] := False;

  Idx := TuiFileSortDirsFirst(Names, IsDir);
  CheckTrue(System.Length(Idx) = 6, 'sort keeps all');
  CheckTrue((Idx[0] = 2) and (Idx[1] = 1), 'dirs first CompareText order');
  { 文件组 CompareText 序（不分大小写；'.' $2E 先于字母，故 .hidden 首） }
  CheckTrue((Idx[2] = 5) and (Idx[3] = 3) and (Idx[4] = 0) and (Idx[5] = 4),
    'files follow CompareText order');

  SetLength(Names, 5);
  Names[0] := 'src/main.pas'; Names[1] := 'src/util.pas';
  Names[2] := 'docs/guide.md'; Names[3] := 'readme.md';
  Names[4] := 'src/nested/deep.pas';
  Grp := TuiFileGroupTop(Names);
  CheckTrue(System.Length(Grp) = 5, 'groups same length');
  CheckTrue((Grp[0] = 0) and (Grp[1] = 0) and (Grp[4] = 0), 'same top dir same group');
  CheckTrue(Grp[2] = 1, 'second top dir second group');
  CheckTrue(Grp[3] <> Grp[0], 'bare name own group');

  SetLength(Names, 4);
  Names[0] := 'readme.md'; Names[1] := '.hidden';
  Names[2] := 'src/.secret'; Names[3] := 'src/main.pas';
  Vis := TuiFileHiddenVisible(Names, False);
  CheckTrue(System.Length(Vis) = 2, 'hidden filtered by default');
  CheckTrue((Vis[0] = 0) and (Vis[1] = 3), 'visible mapping');
  Vis := TuiFileHiddenVisible(Names, True);
  CheckTrue(System.Length(Vis) = 4, 'show-hidden keeps all');
end;

{ FM-D file-generation-fence：旧包丢弃 + 初值 0，同包/新包放行 }
procedure TestFileGenerationFence;
var
  B: TSessionCompletionBox;
  Names: array of string;
begin
  CheckTrue(FileGlobGenerationFence(3, 5), 'stale generation dropped');
  CheckTrue(not FileGlobGenerationFence(5, 5), 'same generation passes');
  CheckTrue(not FileGlobGenerationFence(7, 5), 'new generation passes');
  CheckTrue(FileGlobGenerationFence(-1, 0), 'negative stale dropped');

  TuiCompletionBoxInit(B);
  CheckTrue(B.FileGeneration = 0, 'generation init zero');
  CheckTrue(not FileGlobGenerationFence(B.FileGeneration, B.FileGeneration),
    'init generation passes fence');
end;

{ FM-D SetFileNames 接线：旧包丢弃不重算、新包落账推进世代（经 TCompletionCtl 真路；
  构造需 state/editor/nil-sync 三件——nil editor 时 Compute 读 FEditor.Content
  会 AV，故本门测只用 SetFileNames 的栅栏分支可达面：先把世代抬到 5，
  旧包 3 必丢（False，不触 Compute）；同包/新包分支走纯面等价路径断言，
  真落账面由会话级门测覆盖） }
{ 审查批次1 medium（2026-11-28）：**SetFileNames 必须收束 @文件两态机**。
  旧实现只复位 Dir* 标志，不清 FilePending/FileSent ⇒ 一旦 pending 置位，
  进程内再无复位路径 ⇒ @文件补全弹层**永远空候选**且无提示。
  **门的形式（诚实）**：行为门需要在 pending 置位态下调用 SetFileNames，
  而 FBox 私有、且 FEditor=nil 时 Compute 会崩——要么加测试缝（污染生产
  API），要么造假 editor（脆弱）。故用**源码不变量门**：断言 SetFileNames
  体内同时收束 FilePending 与 FileSent。删任一行即红。 }
procedure TestSetFileNamesSettlesPendingInvariant;
var
  Src, Body: string;
  LPos, LEnd: Integer;
begin
  Src := '';
  if FileExists('src/code888.tui.session.completion.pas') then
    Src := ReadFileText('src/code888.tui.session.completion.pas')
  else if FileExists('../../src/code888.tui.session.completion.pas') then
    Src := ReadFileText('../../src/code888.tui.session.completion.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable from cwd; invariant gate skipped');
    Exit;
  end;
  LPos := Pos('function TCompletionCtl.SetFileNames(', Src);
  CheckTrue(LPos > 0, 'SetFileNames found');
  Body := Copy(Src, LPos, 3000);
  LEnd := Pos('end;', Body);
  if LEnd > 0 then
    Body := Copy(Body, 1, LEnd);
  CheckTrue(Pos('FBox.FilePending := False;', Body) > 0,
    'SetFileNames must clear FilePending (else @file candidates stay empty forever)');
  CheckTrue(Pos('FBox.FileSent := True;', Body) > 0,
    'SetFileNames must mark FileSent (same semantics as TuiCompletionBoxSetFiles)');
end;

procedure TestFileNamesGenerationGate;
var
  St: TTuiState;
  Ctl: TCompletionCtl;
  Names: array of string;
begin
  St := TuiStateInit;
  Ctl := TCompletionCtl.Create(@St, nil, Default(TTuiTheme), nil);
  try
    SetLength(Names, 2);
    Names[0] := 'src/a.pas';
    Names[1] := 'src/b.pas';
    CheckTrue(Ctl.SetFileNames(Names, 5), 'gen 5 accepted');
    CheckTrue(not Ctl.SetFileNames(Names, 3), 'stale gen 3 dropped');
    CheckTrue(Ctl.SetFileNames(Names, 5), 'same gen 5 passes');
    CheckTrue(Ctl.SetFileNames(Names, 9), 'new gen 9 accepted');
  finally
    Ctl.Free;
  end;
end;

{ FM-G file-preview-caps：行帽 + 截断行 + 单行字节帽 + 二进制占位 + 空 }
procedure TestFilePreviewCaps;
var
  Lines, OutLines: TStringArray;
  LI: Integer;
begin
  { 行帽：33 行输入取 32 + 截断行。 }
  SetLength(Lines, 33);
  for LI := 0 to 32 do
    Lines[LI] := 'line ' + IntToStr(LI + 1);
  OutLines := TuiFilePreviewRows(Lines,
    CODE888_TUI_FILE_PREVIEW_MAX_ROWS, CODE888_TUI_FILE_PREVIEW_MAX_BYTES);
  CheckTrue(System.Length(OutLines) =
    CODE888_TUI_FILE_PREVIEW_MAX_ROWS + 1, 'rows cap + truncated line');
  CheckEqual('line 32', OutLines[31], 'last kept line');
  CheckEqual('… truncated', OutLines[32], 'truncation marker');

  { 恰帽：32 行无截断行。 }
  SetLength(Lines, 32);
  for LI := 0 to 31 do
    Lines[LI] := 'r' + IntToStr(LI);
  OutLines := TuiFilePreviewRows(Lines,
    CODE888_TUI_FILE_PREVIEW_MAX_ROWS, CODE888_TUI_FILE_PREVIEW_MAX_BYTES);
  CheckTrue(System.Length(OutLines) = 32, 'exact cap no marker');

  { 单行字节帽：超长行截到 MaxBytes。 }
  SetLength(Lines, 1);
  Lines[0] := 'abcdefghij';
  OutLines := TuiFilePreviewRows(Lines, 32, 4);
  CheckTrue(System.Length(OutLines) = 1, 'one line kept');
  CheckEqual('abcd', OutLines[0], 'line truncated to bytes');

  { 二进制：NUL 即整面占位。 }
  SetLength(Lines, 2);
  Lines[0] := 'ok';
  Lines[1] := 'a' + #0 + 'b';
  OutLines := TuiFilePreviewRows(Lines, 32, 32768);
  CheckTrue(System.Length(OutLines) = 1, 'binary single placeholder');
  CheckEqual('<binary>', OutLines[0], 'binary marker');

  { 空：回空数组。 }
  Lines := nil;
  OutLines := TuiFilePreviewRows(Lines, 32, 32768);
  CheckTrue(System.Length(OutLines) = 0, 'empty returns empty');
end;

{ FM-O file-range-clamp：N-M/N,/单个N + 越界钳制 + 逆序交换 + 非法空 }
procedure TestFileRangeClamp;
var
  F, T: Integer;
begin
  TuiFileRangeParse('src/a.pas#3-7', 100, F, T);
  CheckTrue((F = 3) and (T = 7), 'N-M range');

  TuiFileRangeParse('src/a.pas#7-3', 100, F, T);
  CheckTrue((F = 3) and (T = 7), 'reversed swapped');

  TuiFileRangeParse('src/a.pas#5', 100, F, T);
  CheckTrue((F = 5) and (T = 5), 'single line');

  TuiFileRangeParse('src/a.pas#5,', 100, F, T);
  CheckTrue((F = 5) and (T = 100), 'N-comma to end');

  TuiFileRangeParse('src/a.pas#1-9999', 10, F, T);
  CheckTrue((F = 1) and (T = 10), 'upper clamped');

  TuiFileRangeParse('src/a.pas#0-3', 10, F, T);
  CheckTrue((F = 1) and (T = 3), 'lower clamped');

  TuiFileRangeParse('src/a.pas', 100, F, T);
  CheckTrue((F = 0) and (T = 0), 'no hash no range');

  TuiFileRangeParse('src/a.pas#', 100, F, T);
  CheckTrue((F = 0) and (T = 0), 'empty spec no range');

  TuiFileRangeParse('src/a.pas#x-y', 100, F, T);
  CheckTrue((F = 0) and (T = 0), 'illegal no range');

  TuiFileRangeParse('we#ird.pas#2-4', 100, F, T);
  CheckTrue((F = 2) and (T = 4), 'last hash wins');

  TuiFileRangeParse('src/a.pas#3-7', 0, F, T);
  CheckTrue((F = 0) and (T = 0), 'zero max no range');

  TuiFileRangeClamp(F, T, 10);
  CheckTrue((F = 0) and (T = 0), 'clamp keeps empty empty');
  F := 9; T := 2;
  TuiFileRangeClamp(F, T, 10);
  CheckTrue((F = 2) and (T = 9), 'clamp swaps reversed');
  F := -5; T := 999;
  TuiFileRangeClamp(F, T, 10);
  CheckTrue((F = 1) and (T = 10), 'clamp pins bounds');
end;

{ FM-O file-filter-range-tail：区间后缀剥除后匹配 + 含 '#' 文件名 + 空名跳过 +
  csFile 写出保留区间归一 + 路径腿空名跳过 }
procedure TestFileFilterRangeTail;
var
  LBase, LSpec: string;
  OutArr: TCompletionEntryArray;
  Cnt: Integer;
  Files: array of string;
  Dirs: TDirEntryArray;
  E: TCompletionEntry;
  NT: string;
  NC: Integer;
begin
  CheckTrue(TuiFileRangeTail('@docs/re#3-5', LBase, LSpec), 'tail split');
  CheckEqual('@docs/re', LBase, 'tail base');
  CheckEqual('3-5', LSpec, 'tail spec');
  CheckTrue(not TuiFileRangeTail('@docs/re', LBase, LSpec), 'no tail');
  CheckEqual('@docs/re', LBase, 'no tail base passthrough');
  CheckTrue(TuiFileRangeTail('we#ird.pas#2-4', LBase, LSpec), 'hash name tail');
  CheckEqual('we#ird.pas', LBase, 'hash name base');
  CheckTrue(not TuiFileRangeTail('@#3', LBase, LSpec), 'empty base kept');
  CheckEqual('@#3', LBase, 'empty base passthrough');
  CheckTrue(TuiFileRangeTail('@a#', LBase, LSpec), 'trailing hash split');
  CheckEqual('', LSpec, 'trailing hash empty spec');
  CheckEqual('src/a.pas', TuiFileFilterBase('src/a.pas#3-7'), 'filter base');
  CheckEqual('src/a.pas', TuiFileFilterBase('src/a.pas'), 'filter no tail same');

  { 区间后缀剥除后匹配：filter 带区间仍命中。 }
  SetLength(Files, 2);
  Files[0] := 'docs/readme.md';
  Files[1] := 'src/a.pas';
  SetLength(OutArr, 64);
  Cnt := 0;
  TuiCompletionBuildFile('docs/re#3-5', Files, OutArr, Cnt);
  CheckTrue(Cnt = 1, 'range tail matches base');
  CheckEqual('docs/readme.md', OutArr[0].Text, 'range candidate path');

  { 空名跳过：文件腿 + 路径腿均不收空名。 }
  SetLength(Files, 2);
  Files[0] := '';
  Files[1] := 'docs/readme.md';
  Cnt := 0;
  TuiCompletionBuildFile('', Files, OutArr, Cnt);
  CheckTrue(Cnt = 1, 'file leg skips empty');
  SetLength(Dirs, 2);
  Dirs[0].Name := '';
  Dirs[0].IsDir := False;
  Dirs[1].Name := 'docs';
  Dirs[1].IsDir := True;
  Cnt := 0;
  System.SetLength(OutArr, 64);
  OutArr := TuiCompletionBuild(ckPath, '', EmptyCmds, Dirs, EmptySess);
  CheckTrue(System.Length(OutArr) = 1, 'path leg skips empty');

  { csFile 写出保留区间：逆序归一 + 零值保留 + 文件名 '#' 不误杀。
    候选为全路径（FM-C 同源），'@' 保留，无双写。 }
  E.Source := csFile;
  E.Text := 'src/a.pas';
  E.Detail := 'file';
  TuiCompletionApply('see @src/a#7-3', 5, 10, E, NT, NC);
  CheckEqual('see @src/a.pas#3-7', NT, 'apply keeps normalized range');
  CheckTrue(NC = 18, 'caret after suffix');
  TuiCompletionApply('see @src/a#0', 5, 8, E, NT, NC);
  CheckEqual('see @src/a.pas#1', NT, 'zero clamps to one');
  TuiCompletionApply('see @src/a#', 5, 7, E, NT, NC);
  CheckEqual('see @src/a.pas#', NT, 'trailing hash raw kept');
  TuiCompletionApply('see @we#ird', 5, 7, E, NT, NC);
  CheckEqual('see @src/a.pas', NT, 'hash name no range');
  E.Source := csPath;
  TuiCompletionApply('run ./sm', 5, 4, E, NT, NC);
  CheckTrue(Pos('#', NT) = 0, 'path write adds no range');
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
  T.Test('file-sort-group-hidden (FM-C)', @TestFileSortGroupHidden);
  T.Test('file-generation-fence (FM-D)', @TestFileGenerationFence);
  T.Test('file-names-generation-gate (FM-D)', @TestFileNamesGenerationGate);
  T.Test('set file names settles pending (m)', @TestSetFileNamesSettlesPendingInvariant);
  T.Test('file-preview-caps (FM-G)', @TestFilePreviewCaps);
  T.Test('file-range-clamp (FM-O)', @TestFileRangeClamp);
  T.Test('file-filter-range-tail (FM-J/FM-O)', @TestFileFilterRangeTail);
  if not T.Run then
    Halt(1);
end.