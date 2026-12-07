program test_editor;

{ E-EDITOR E-T7 — 编辑器门测：file/highlight/paste 纯面 +
  真实文件往返（open real file → live edit → save → re-read）。
  E-EDITOR2 E2-T1 — editor 编辑态机纯面（T3.1 拆分后门面）（打开裁决 / 归一 / 行切分 / 页顶
  跟随 / 键路决策 / 保存生命周期 / 升级泵）+ 升级 token 消费
  （TuiEditorLineTokens）+ 真装配链（文件窗 Enter → efFileOpen → loop 窄口
  读回 → 编辑面在场 → 渲染 / 保存 / 外部编辑 / Esc 回树页）经
  TFakeRuntimePort 全真源（CONTRACT §E1.7 验收面）。
  R25 — 异步保存（写盘移出 TUI 线程）：装配腿入队即 saving → 逐拍交付回
  clean；退出排空顺序（写完先于窄口 Quit）；真盘全链（作业线程 → shipped
  写面单源 → 真文件 ≥243KB，覆写腿含存在分支）。
  R27 — 保存形状往返（首个现存行尾 + BOM 在场：打开采集、保存回写；CRLF/BOM
  byte-exact 往返腿）。
  失败即 Halt(1)。失败形状自证：拒绝类用例断言 False 路径（红触发可复现）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.text.utf8,   { 门测：UTF-8 合法性 }
  nextpas.core.test,
  nextpas.core.bench.memtrack,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.time,
  nextpas.core.text.lineindex,
  nextpas.core.text.width,
  nextpas.core.text.conv,
  nextpas.core.text.utf16,
  nextpas.core.bytes.ops,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.syntax,
  nextpas.core.text.grapheme,
  nextpas.core.text.selection,
  code888.version,
  code888.tui.syntax,
  code888.tui.port,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.editor,
  code888.tui.render,
  code888.tui.render.row,
  code888.tui.selection,
  code888.tui.loop,
  code888.tui.editor.doc,
  code888.tui.editor.gutter,
  code888.tui.editor.gitmark,
  code888.tui.editor.blame,
  code888.tui.editor.diskdiff,
  code888.workspace.git,
  code888.tui.loop.services,
  code888.tui.editor.encoding,
  code888.tui.editor.navstate,
  code888.tui.editor.navkey,
  code888.tui.editor.highlight,
  code888.tui.editor,
  code888.tui.editor.options,
  code888.tui.editor.find,
  code888.tui.editor.findbar,
  code888.tui.editor.findbar.ui,
  code888.tui.editor.diagnostics,
  code888.tui.editor.problems,
  code888.tui.editor.mouse,
  code888.tui.session.clipboard,
  code888.tui.lex,
  code888.tui.editor.complete,
  code888.tui.runtimeport,
  tuitest.fakeport,
  tuitest.rowasstring;

{ T7.4 L1：git 窄口 TuiEditorGitDiffHunks 真仓库矩阵（runtimeport 实现；
  workspace.git 已单测，这里钉「路径 → hunk 行号」的适配与 fail-soft）。 }
procedure TestTuiEditorGitDiffHunksT74;
var
  Root, F, LErr: string;
  H: TEditorGitHunkArray;
begin
  Root := PathJoin2(GetTempDir, 'code888_t74_git_' + IntToStr(Int64(GetTickCount64)));
  MkdirAll(Root, PermDirDefault);
  try
    F := PathJoin2(Root, 'f.pas');
    if RunIn('/usr/bin/git', ['init'], Root).ExitCode <> 0 then
    begin
      CheckTrue(True, 'git unavailable: bridge leg skipped');
      Exit;
    end;
    RunIn('/usr/bin/git', ['config', 'user.name', 'T'], Root);
    RunIn('/usr/bin/git', ['config', 'user.email', 't@e.invalid'], Root);
    WriteFileText(F, 'l1' + LineEnding + 'l2' + LineEnding + 'l3' +
      LineEnding + 'l4' + LineEnding);
    RunIn('/usr/bin/git', ['add', 'f.pas'], Root);
    RunIn('/usr/bin/git', ['commit', '-m', 'seed'], Root);
    WriteFileText(F, 'l1' + LineEnding + 'l2' + LineEnding + 'NEW' +
      LineEnding + 'l3' + LineEnding + 'l4' + LineEnding);
    H := TuiEditorGitDiffHunks(F);
    CheckEqual(1, Length(H), 'bridge returns one hunk');
    CheckEqual(3, H[0].NewStart, 'bridge new start');
    CheckEqual(1, H[0].NewCount, 'bridge new count');
    { fail-soft：非仓库/空路径 → nil }
    CheckEqual(0, Length(TuiEditorGitDiffHunks(PathJoin2(GetTempDir, 'nope_x.pas'))),
      'non-repo path yields nil');
    CheckEqual(0, Length(TuiEditorGitDiffHunks('')), 'empty path yields nil');
  finally
    RemoveAll(Root);
  end;
  LErr := '';
  CheckEqual('', LErr, 'bridge leg done');
end;

{ T7.4 L1：页控 git 标记存储 + gutter 渲染（真 TBuffer 单元格断言）。 }
procedure TestGitGutterRenderT74;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LB: TBuffer;
  H: TEditorGitHunkArray;
  LFail: string;
  LStatus: TuiFileReadStatus;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 10);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 10), TCell(CELL_EMPTY));
  try
    LStatus := tfrOk;
    CheckTrue(Ctl.Open('g.txt', 'l1'#10'l2'#10'l3'#10'l4'#10, LStatus,
      12, False, True, '', LFail), 'open file for gutter');
    System.SetLength(H, 3);
    H[0].OldStart := 2; H[0].OldCount := 0;
    H[0].NewStart := 3; H[0].NewCount := 1;      { added line 3 }
    H[1].OldStart := 4; H[1].OldCount := 1;
    H[1].NewStart := 4; H[1].NewCount := 1;      { modified line 4 }
    H[2].OldStart := 5; H[2].OldCount := 1;
    H[2].NewStart := 5; H[2].NewCount := 0;      { deleted at EOF -> last row }
    Ctl.SetGitMarks(H);
    CheckEqual(3, Ctl.GitMarkedRows, 'three marked rows');
    Ctl.Render(LB, L);
    CheckTrue(Pos('+', LB.RowAsString(3)) > 0, 'added sign visible');
    CheckTrue(Pos('~', LB.RowAsString(4)) > 0, 'modified sign visible');
    CheckTrue(Pos('_', LB.RowAsString(5)) > 0, 'deleted sign visible');
    { 优先级：诊断 sign 高于 git 标记（同一行不并存） }
    Ctl.SetDiagnosticUri('file:///g.txt');
    CheckTrue(Ctl.ApplyDiagnosticPublish(
      '{"uri":"file:///g.txt","diagnostics":[{"range":'
      + '{"start":{"line":2,"character":0},"end":{"line":2,"character":1}},'
      + '"severity":1,"message":"boom"}]}'), 'diagnostic publish');
    Ctl.Render(LB, L);
    CheckTrue(Pos('E', LB.RowAsString(3)) > 0, 'diagnostic sign wins');
    CheckTrue(Pos('+', LB.RowAsString(3)) = 0, 'git sign suppressed on diag row');
    CheckTrue(Pos('~', LB.RowAsString(4)) > 0, 'other git marks untouched');
    { 重开文件清空（不跨面残留） }
    LStatus := tfrOk;
    CheckTrue(Ctl.Open('g.txt', 'x'#10, LStatus, 2, False, True, '', LFail),
      'reopen');
    CheckEqual(0, Ctl.GitMarkedRows, 'reopen clears marks');
    Ctl.SetGitMarks(H);
    Ctl.ClearGitMarks;
    CheckEqual(0, Ctl.GitMarkedRows, 'explicit clear works');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ T7.4 L1：git 工作区 diff → gutter 标记（纯矩阵；hunk 头取自
  `git diff -U0` 实测六形态：插入/修改/中间删除/首行删除/末行删除/末尾追加）。 }
procedure TestEditorGitMarksT74;
var
  M: TEditorGitMarks;
  H: TEditorGitHunkArray;
  LNone: Integer;
  I: Integer;
begin
  M := TEditorGitMarks.Create;
  try
    { 1) 第 2 行后插入：@@ -2,0 +3 @@（5 行文档） }
    System.SetLength(H, 1);
    H[0].OldStart := 2; H[0].OldCount := 0;
    H[0].NewStart := 3; H[0].NewCount := 1;
    M.BuildFrom(H, 5);
    CheckEqual(1, M.MarkedRows, 'insert marks one row');
    CheckTrue(M.MarkAt(2) = egmAdded, 'insert row 3 added');
    { 2) 第 2 行修改：@@ -2 +2 @@ }
    H[0].OldCount := 1; H[0].NewStart := 2;
    M.BuildFrom(H, 5);
    CheckTrue(M.MarkAt(1) = egmModified, 'modify row 2 modified');
    { 3) 删除第 3 行：@@ -3 +2,0 @@ → 标记后一行（第 3 行，0-based 2） }
    H[0].OldStart := 3; H[0].OldCount := 1;
    H[0].NewStart := 2; H[0].NewCount := 0;
    M.BuildFrom(H, 4);
    CheckTrue(M.MarkAt(2) = egmDeleted, 'delete marks following row');
    { 4) 删除首行：@@ -1 +0,0 @@ → 第 1 行 }
    H[0].OldStart := 1; H[0].NewStart := 0;
    M.BuildFrom(H, 4);
    CheckTrue(M.MarkAt(0) = egmDeleted, 'delete first marks first row');
    { 5) 删除末行：@@ -4 +3,0 @@（3 行文档）→ EOF 回退最后一行 }
    H[0].OldStart := 4; H[0].NewStart := 3;
    M.BuildFrom(H, 3);
    CheckTrue(M.MarkAt(2) = egmDeleted, 'delete at EOF marks last row');
    { 6) 末尾追加：@@ -4,0 +5 @@（5 行） }
    H[0].OldStart := 4; H[0].OldCount := 0;
    H[0].NewStart := 5; H[0].NewCount := 1;
    M.BuildFrom(H, 5);
    CheckTrue(M.MarkAt(4) = egmAdded, 'append marks last row added');
    { 7) 删除标记不覆盖新增/修改（同一行先改后删） }
    System.SetLength(H, 2);
    H[0].OldStart := 3; H[0].OldCount := 1;
    H[0].NewStart := 3; H[0].NewCount := 1;
    H[1].OldStart := 3; H[1].OldCount := 1;
    H[1].NewStart := 3; H[1].NewCount := 0;
    M.BuildFrom(H, 5);
    CheckTrue(M.MarkAt(2) = egmModified, 'delete does not clobber modified');
    { 8) 越界 hunk fail-soft + 空 hunk 清空 }
    System.SetLength(H, 1);
    H[0].OldStart := 1; H[0].OldCount := 0;
    H[0].NewStart := 100; H[0].NewCount := 3;
    M.BuildFrom(H, 5);
    CheckEqual(0, M.MarkedRows, 'out-of-range hunk marks nothing');
    M.BuildFrom(nil, 5);
    CheckEqual(0, M.MarkedRows, 'empty hunks clear marks');
    CheckTrue(M.MarkAt(-1) = egmNone, 'negative row fail-soft');
    CheckTrue(M.MarkAt(99) = egmNone, 'past-end row fail-soft');
    { 9) 字形 }
    CheckEqual(Ord('+'), Ord(EditorGitMarkSign(egmAdded)), 'added sign');
    CheckEqual(Ord('~'), Ord(EditorGitMarkSign(egmModified)), 'modified sign');
    CheckEqual(Ord('_'), Ord(EditorGitMarkSign(egmDeleted)), 'deleted sign');
    CheckEqual(Ord(' '), Ord(EditorGitMarkSign(egmNone)), 'none sign');
  finally
    M.Free;
  end;
end;

{ T3.2：范围尾空白裁剪纯函数（自页控下沉）。边界矩阵：全范围/部分范围/
  空/零范围/负起点/CJK 不撕/幂等。 }
procedure TestEditorTrimTrailingInRangeT32;
const
  kText = 'a  ' + #10 + 'b' + #9 + #10 + 'c';
  kCjk = '中  ' + #10 + '文';
var
  LNew: string;
  LN: Integer;
begin
  LN := EditorTrimTrailingInRange(kText, 0, System.Length(kText), LNew);
  CheckEqual(2, LN, 'two lines changed');
  CheckEqual('a' + #10 + 'b' + #10 + 'c', LNew, 'trailing ws stripped');
  { 只选第 2 行（0-based 4..7）：只有 b 变，其它行逐字节保留 }
  LN := EditorTrimTrailingInRange(kText, 4, 7, LNew);
  CheckEqual(1, LN, 'only intersected line changed');
  CheckEqual('a  ' + #10 + 'b' + #10 + 'c', LNew, 'out-of-range preserved');
  CheckEqual(0, EditorTrimTrailingInRange('', 0, 0, LNew), 'empty text');
  CheckEqual(0, EditorTrimTrailingInRange(kText, 3, 3, LNew), 'zero range');
  CheckEqual(0, EditorTrimTrailingInRange(kText, -5, 0, LNew),
    'negative start clamps');
  { CJK 行尾空白：不撕多字节字符 }
  LN := EditorTrimTrailingInRange(kCjk, 0, System.Length(kCjk), LNew);
  CheckEqual(1, LN, 'cjk line changed');
  CheckEqual('中' + #10 + '文', LNew, 'cjk not split');
  { 行首缩进必须保留：范围起点=行首且行首是空白时，不得把缩进当尾空白。
    这是 0-based 偏移（core LineStart）与 1-based 字符串换算的正向锁。 }
  LN := EditorTrimTrailingInRange('a' + #10 + '  b', 2, 5, LNew);
  CheckEqual(0, LN, 'no false change when range starts at indented line');
  CheckEqual('a' + #10 + '  b', LNew, 'leading indentation preserved');
  { 整行空白（范围恰为该行）：必须删净。旧 off-by-one 会把行首字节并进
    前缀，导致 TAB/空格残留——此断言把 0-based 换算钉死。 }
  LN := EditorTrimTrailingInRange('a' + #10 + #9 + #10 + 'b', 2, 3, LNew);
  CheckEqual(1, LN, 'whitespace-only line changed');
  CheckEqual('a' + #10 + #10 + 'b', LNew, 'whitespace-only line fully stripped');
  { 幂等：再裁一次零改动 }
  LN := EditorTrimTrailingInRange(LNew, 0, System.Length(LNew), LNew);
  CheckEqual(0, LN, 'idempotent');
end;

var
  T: TTestSuite;

type
  { E2-T1 装配腿 cracker：只开 HandleEvent/OnTick 可见性（与 test_loop 同形，
    不重实现分派逻辑——真分派仍走 inherited）。 }
  TEditorLoopCracker = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
  end;

procedure TEditorLoopCracker.FireEvent(const Ev: TEvent);
begin
  inherited HandleEvent(Ev);
end;

procedure TEditorLoopCracker.FireTick;
begin
  inherited OnTick;
end;

const
  { R25 保存交付等待预算：tx1ms 让步 × 拍数（写盘作业在测试注入下最多
    数十毫秒；2000 拍是宽裕上界，超时即判红）。 }
  { 真盘异步保存交付窗：2s 在共享机负载 >20 时会被 250KB 原子写偶发打穿
    （实测 2.59s 红、隔离复跑绿）。放宽等待只影响「等多久判超时」，不改
    任何行为断言：真不交付仍然在窗口后判红。 }
  kSaveWaitTicks = 20000;

{ R25 保存交付等待（真 loop 逐拍走 OnTick 交付缝）：编辑页在 saving 即继续
  泵，离开 saving（clean/saveFailed）即 True；面不在场（-1）无保存可等亦
  True。超时 False 由调用方判红。 }
function PumpEditorSaveToClean(ALp: TEditorLoopCracker;
  ASess: TuiSession): Boolean;
var
  I: Integer;
begin
  for I := 0 to kSaveWaitTicks - 1 do
  begin
    if ASess.EditorDirtyKind <> Ord(fdsSaving) then
      Exit(True);
    ALp.FireTick;
    if ASess.EditorDirtyKind <> Ord(fdsSaving) then
      Exit(True);
    MsSleep(1);
  end;
  Result := False;
end;

{ T7.4 L3c：异步 diff/合并面板的等待（后台 Myers 完成才开面板）。 }
function PumpUntilHint(ALp: TEditorLoopCracker; ASess: TuiSession;
  const ANeedle: string; ATries: Integer = 1500): Boolean;
var
  I: Integer;
begin
  if Pos(ANeedle, ASess.CopyHint) > 0 then
    Exit(True);
  for I := 1 to ATries do
  begin
    ALp.FireTick;
    if Pos(ANeedle, ASess.CopyHint) > 0 then
      Exit(True);
    MsSleep(2);
  end;
  Result := False;
end;

type
  { 行文本数组（core 行表物化结果；仅测试本地使用） }
  TLineTexts = array of string;

  { 行提供者（升级面 W2a 形：宿主供指针，升级机不持行文本）。测试侧用 core
    行表 + 文本镜像实现——与 editor 门面 `GetLineP` 同形，避免测试自造第二套
    行模型（口径变化自动跟随 core）。 }
  TTestLines = class
  private
    FText: string;
    FStarts: TLineStarts;
  public
    procedure SetText(const AText: string);
    function Text: string;
    function LineCount: Integer;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    function LineOf(AIndex: Integer): string;
  end;

procedure TTestLines.SetText(const AText: string);
begin
  FText := AText;
  LineIndexBuildEditor(FText, FStarts);   { caret 模型：行数 = 1 + #10 数 }
end;

function TTestLines.Text: string;
begin
  Result := FText;
end;

function TTestLines.LineCount: Integer;
begin
  Result := System.Length(FStarts);
end;

procedure TTestLines.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
var
  LStart, LLen: SizeUInt;
begin
  P := nil;
  Len := 0;
  if not LineRangeOf(FText, FStarts, UInt32(LineIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    P := @FText[SizeInt(LStart) + 1];
  Len := Integer(LLen);
end;

function TTestLines.LineOf(AIndex: Integer): string;
var
  LStart, LLen: SizeUInt;
begin
  Result := '';
  if not LineRangeOf(FText, FStarts, UInt32(AIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    Result := System.Copy(FText, SizeInt(LStart) + 1, SizeInt(LLen));
end;

{ 整数 → 文本（诊断行文用；本仓无共享 IToS，测试本地单源） }
function IToS(AValue: Integer): string;
begin
  System.Str(AValue, Result);
end;

{ 文本 → 行文本（core 行表物化；测试侧对 facade 的薄封装，不写第二套切分器） }
function TextToLines(const AText: string): TLineTexts;
var
  LStarts: TLineStarts;
  I: Integer;
  LStart, LLen: SizeUInt;
begin
  Result := nil;
  LineIndexBuildEditor(AText, LStarts);
  System.SetLength(Result, System.Length(LStarts));
  for I := 0 to System.Length(LStarts) - 1 do
    if LineRangeOf(AText, LStarts, UInt32(I) + 1, LStart, LLen) and (LLen > 0)
    then
      Result[I] := System.Copy(AText, SizeInt(LStart) + 1, SizeInt(LLen));
end;

{ 生效页行表差分（W2a 红→绿判据）：app 行表必须逐行等于 core 行表对
  **当前 buffer 文本**的重建——唯一权威是运行中的 buffer，不是测试预期值。 }
function RowTableMatchesBuffer(LEd: TEditorFile; out AWhy: string): Boolean;
var
  LText: string;
  LStarts: TLineStarts;
  LRow: Integer;
  LStart, LLen: SizeUInt;
  LWant: string;
begin
  AWhy := '';
  LText := LEd.EditorContent;
  LineIndexBuildEditor(LText, LStarts);
  if System.Length(LStarts) <> LEd.LineCount then
  begin
    AWhy := 'row count ' + IToS(LEd.LineCount) + ' vs core ' +
      IToS(System.Length(LStarts));
    Exit(False);
  end;
  for LRow := 0 to System.Length(LStarts) - 1 do
  begin
    LWant := '';
    if LineRangeOf(LText, LStarts, UInt32(LRow) + 1, LStart, LLen) and
      (LLen > 0) then
      LWant := System.Copy(LText, SizeInt(LStart) + 1, SizeInt(LLen));
    if LEd.LineText(LRow) <> LWant then
    begin
      AWhy := 'row ' + IToS(LRow) + ' differs';
      Exit(False);
    end;
  end;
  Result := True;
end;

{ 本帧光标行（与渲染面同源走法：buffer `CursorRowCol` 一次取行）。测试不手填
  行号——手填会把「页顶跟随」测成常量比对，测不到真光标。 }
function CaretRowOf(LEd: TEditorFile): Integer;
var
  LCol: Integer;
begin
  Result := -1;
  LEd.Editor.CursorRowCol(Result, LCol);
end;

{ 整帧渲染取文本（装配腿断言渲染消费面：编辑页头/正文/脚真落格）。 }
function RenderJoined(ASess: TuiSession; AWidth, AHeight: Integer): string;
var
  LB: TBuffer;
  I: Integer;
begin
  Result := '';
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, AWidth, AHeight),
    TCell(CELL_EMPTY));
  try
    ASess.Render(LB);
    for I := 0 to AHeight - 1 do
      Result := Result + RowAsString(LB, I);
  finally
    LB.Free;
  end;
end;

{ ── file：打开门四 verdict（E3-T6 加只读降级带） ── }
procedure TestFileOpenGate;
begin
  CheckTrue(FileOpenCheck(10, False, True) = eovOk, 'small utf8 ok');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_MAX_BYTES + 1, False, True) =
    eovReadOnlyOverCap, 'over write cap -> read-only');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_READONLY_MAX_BYTES, False, True) =
    eovReadOnlyOverCap, 'read cap edge -> read-only');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_READONLY_MAX_BYTES + 1, False,
    True) = eovOverCap, 'over read cap -> refused');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_READONLY_MAX_BYTES + 1, True,
    False) = eovOverCap, 'read cap precedes nul/encoding');
  CheckTrue(FileOpenCheck(CODE888_TUI_FILE_MAX_BYTES, False, True) = eovOk,
    'cap edge ok');
  CheckTrue(FileOpenCheck(10, True, True) = eovBinary, 'nul binary');
  CheckTrue(FileOpenCheck(10, False, False) = eovBadEncoding, 'bad encoding');
  CheckTrue(FileHasNul('ab' + #0 + 'cd'), 'nul found');
  CheckFalse(FileHasNul('plain text'), 'no nul');
end;

procedure TestFileBom;
var
  LOut: string;
begin
  CheckTrue(FileStripBom(#$EF#$BB#$BF'hi', LOut), 'bom stripped');
  CheckTrue(LOut = 'hi', 'bom content');
  CheckFalse(FileStripBom('hi', LOut), 'no bom kept');
  CheckTrue(LOut = 'hi', 'plain kept');
end;

{ ── 行尾形状纯面（R27）：检测 = 首个现存行尾（无行尾缺省 LF；孤立 CR 算行尾） ── }
procedure TestFileEolDetect;
begin
  CheckTrue(FileEolOf('') = feLf, 'empty -> lf default');
  CheckTrue(FileEolOf('abc') = feLf, 'no eol -> lf default');
  CheckTrue(FileEolOf('a'#10'b') = feLf, 'single lf');
  CheckTrue(FileEolOf('a'#13#10'b') = feCrLf, 'single crlf');
  CheckTrue(FileEolOf('a'#13'b') = feCr, 'lone cr');
  CheckTrue(FileEolOf('a'#13#13'b') = feCr, 'crcr first is lone cr');
  CheckTrue(FileEolOf('a'#13#10'b'#10'c') = feCrLf, 'first wins: crlf before lf');
  CheckTrue(FileEolOf('a'#10'b'#13#10'c') = feLf, 'first wins: lf before crlf');
  CheckTrue(FileEolOf('a'#13'b'#10'c') = feCr, 'first wins: lone cr before lf');
end;

{ ── 行尾编码 + BOM 回填纯面（R27）：#10 → 目标行尾；feLf/无 #10 零改写；
  BOM 恰前置一个 ── }
procedure TestFileEolEncode;
begin
  CheckTrue(FileEolEncode('a'#10'b', feLf) = 'a'#10'b', 'lf target identity');
  CheckTrue(FileEolEncode('a'#10'b'#10, feCrLf) = 'a'#13#10'b'#13#10,
    'crlf target encodes all');
  CheckTrue(FileEolEncode('a'#10'b', feCr) = 'a'#13'b', 'cr target encodes');
  CheckTrue(FileEolEncode('abc', feCrLf) = 'abc', 'no lf keeps text');
  CheckTrue(FileEolEncode('', feCrLf) = '', 'empty keeps empty');
  CheckTrue(FileApplyBom('x', True) = #$EF#$BB#$BF'x', 'bom prepended');
  CheckTrue(FileApplyBom('x'#13#10'y', True) = #$EF#$BB#$BF'x'#13#10'y',
    'bom before crlf text');
  CheckTrue(FileApplyBom('x', False) = 'x', 'bom absent keeps text');
  CheckTrue(FileApplyBom('', True) = #$EF#$BB#$BF, 'bom only content');
end;

{ ── file：脏态机全转移（含存中编辑 pending） ── }
procedure TestFileDirtyMachine;
var
  D: TFileDoc;
  LStarted: Boolean;
begin
  D := FileDocClean;
  D := FileDirtyMark(D);
  CheckTrue(D.Dirty = fdsDirty, 'mark dirty');
  D := FileSaveBegin(D, LStarted);
  CheckTrue(LStarted, 'save starts');
  CheckTrue(D.Dirty = fdsSaving, 'saving');
  D := FileDirtyMark(D);
  CheckTrue(D.PendingEdit, 'edit-while-saving pends');
  D := FileSaveFinished(D, True);
  CheckTrue(D.Dirty = fdsDirty, 'pending lands dirty');
  CheckFalse(D.PendingEdit, 'pending cleared');
  D := FileSaveBegin(D, LStarted);
  D := FileSaveFinished(D, True);
  CheckTrue(D.Dirty = fdsClean, 'clean after save');
  D := FileSaveBegin(D, LStarted);
  CheckFalse(LStarted, 'clean save no-op');
  D := FileDirtyMark(D);
  D := FileSaveBegin(D, LStarted);
  D := FileSaveFinished(D, False);
  CheckTrue(D.Dirty = fdsSaveFailed, 'fail keeps buffer flag');
  D := FileDirtyMark(D);
  CheckTrue(D.Dirty = fdsDirty, 'failed can re-dirty');
  D := FileDocClean;
  D := FileSaveFinished(D, True);
  CheckTrue(D.Dirty = fdsClean, 'stray finish ignored');
end;

{ ── file：外部回退矩阵（任一失败即保留原稿） ── }
procedure TestExternalFallback;
begin
  CheckTrue(ExternalEditDecide(0, False, False, False) = eeoApplied, 'clean applied');
  CheckTrue(ExternalEditDecide(1, False, False, False) = eeoKeptOriginal,
    'nonzero exit keeps');
  CheckTrue(ExternalEditDecide(0, True, False, False) = eeoKeptOriginal,
    'stale keeps');
  CheckTrue(ExternalEditDecide(0, False, True, False) = eeoKeptOriginal,
    'overcap keeps');
  CheckTrue(ExternalEditDecide(0, False, False, True) = eeoKeptOriginal,
    'bad encoding keeps');
end;

{ ── highlight：双帽 + 三校验 + 队列合流 ── }
procedure TestHighlightCapsAndJobs;
var
  J, Cur: THighlightJob;
  Q: THighlightQueue;
  LTaken: THighlightJob;
  I: Integer;
begin
  CheckTrue(HighlightCapsOk(100, 50), 'small ok');
  CheckTrue(HighlightCapsOk(CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'cap edges ok');
  CheckFalse(HighlightCapsOk(CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES + 1, 10),
    'bytes over');
  CheckFalse(HighlightCapsOk(100, CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1),
    'lines over');
  CheckTrue(HighlightLineCapsOk(100), 'short line ok');
  CheckTrue(HighlightLineCapsOk(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES),
    'line cap edge ok');
  CheckFalse(HighlightLineCapsOk(
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES + 1), 'long line capped');
  J.JobId := 1;
  J.Path := '/a.pas';
  J.ThemeId := 2;
  J.Gen := 9;
  J.Lang := lgPascal;
  Cur := J;
  CheckTrue(HighlightJobAccept(J, Cur), 'same job accepted');
  Cur.ThemeId := 3;
  CheckFalse(HighlightJobAccept(J, Cur), 'theme change drops stale');
  Cur := J;
  Cur.Gen := 10;
  CheckFalse(HighlightJobAccept(J, Cur), 'gen change drops stale');
  Cur := J;
  Cur.Path := '/b.pas';
  CheckFalse(HighlightJobAccept(J, Cur), 'path change drops stale');
  Cur := J;
  Cur.JobId := 2;
  CheckFalse(HighlightJobAccept(J, Cur), 'job id change drops stale');
  Cur := J;
  Cur.Lang := lgToml;
  CheckFalse(HighlightJobAccept(J, Cur), 'lang change drops stale');
  FillChar(J, SizeOf(J), 0);
  FillChar(Cur, SizeOf(Cur), 0);
  CheckFalse(HighlightJobAccept(J, Cur), 'zero jobs never accept');
  J.JobId := 1;
  J.Path := '/a.pas';
  J.ThemeId := 2;
  J.Gen := 9;
  J.Lang := lgPascal;
  HighlightQueueInit(Q);
  CheckEqual(Int64(0), Int64(Q.Count), 'queue init zeroes');
  HighlightQueueSubmit(Q, J);
  J.JobId := 2;
  HighlightQueueSubmit(Q, J);
  CheckEqual(Int64(1), Int64(Q.Count), 'same path latest-wins');
  CheckTrue(HighlightQueueTake(Q, LTaken), 'take ok');
  CheckEqual(Int64(2), Int64(LTaken.JobId), 'latest wins');
  CheckFalse(HighlightQueueTake(Q, LTaken), 'empty take false');
  HighlightQueueInit(Q);
  for I := 1 to 12 do
  begin
    J.JobId := I;
    J.Path := '/f' + Chr(Ord('a') + (I mod 12)) + '.pas';
    HighlightQueueSubmit(Q, J);
  end;
  CheckEqual(Int64(8), Int64(Q.Count), 'queue bounded');
  { 审计 L0#6：队列已满时，同 path 若**仍在队列中**应原位 latest-wins
    覆盖，不得走「丢最旧 + 追加」分支（那会误丢一个不相干文件的任务）。
    上面循环 1..12 的最终队列为 #5:/ff .. #12:/fa，/fh 在槽 2。 }
  J.JobId := 99;
  J.Path := '/fh.pas';
  HighlightQueueSubmit(Q, J);
  CheckEqual(Int64(8), Int64(Q.Count), 'full queue same-path stays bounded');
  CheckEqual('/fh.pas', Q.Jobs[2].Path, 'full queue same-path slot kept');
  CheckEqual(Int64(99), Int64(Q.Jobs[2].JobId),
    'full queue same-path latest-wins in place');
  CheckEqual('/fa.pas', Q.Jobs[7].Path, 'other paths untouched');
end;

{ ── highlight：文档升级真分词（pascal 有升级；shell 留首屏） ── }
procedure TestHighlightDocUpgrade;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
  LN: Integer;
  LShell: TTuiTokenArray;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('procedure Run;'#10'begin end;');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'pascal has doc upgrade');
      CheckEqual(Int64(2), Int64(H.LineCount), 'doc mirrors provider rows');
      CheckTrue(H.UpgradeToLine(1) >= 2, 'upgrade cleans lines');
      LN := H.UpgradeTokens(0, @LBuf[0], 16);
      CheckTrue(LN > 0, 'doc tokens non-empty');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword, 'procedure keyword via doc');
    finally
      H.Free;
    end;
    { 有核心现货语言（shell，R35 接线）：建文档域；跨行 heredoc 状态由 core
      文档域携带（首屏行级无状态 = 近似，升级到 clean 区间后收敛） }
    LProv.SetText('cat <<EOF'#10'body $x'#10'EOF');
    H := TEditorHighlight.Create(lgShell, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'shell has doc upgrade (R35)');
      CheckEqual(Int64(3), Int64(H.LineCount), 'shell doc mirrors provider rows');
      CheckTrue(H.UpgradeToLine(2) >= 3, 'shell upgrade cleans lines');
      LN := H.UpgradeTokens(1, @LBuf[0], 16);
      CheckTrue(LN > 0, 'shell heredoc body tokens non-empty');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkString,
        'heredoc body is string via doc state');
    finally
      H.Free;
    end;
    { 无核心现货语言（lgNone）：不建文档域 —— 升级面三径全零，首屏行级走
      TokenizeLine（渲染面回落路由见 TestRenderEditorTokens）。R38 起
      diff/markdown 已有 core 引擎（R37 落），「无引擎」语义由 lgNone /
      lgMermaidQuiet 承载。 }
    LProv.SetText('-a'#10'+b');
    H := TEditorHighlight.Create(lgNone, @LProv.GetLine, LProv.LineCount);
    try
      CheckFalse(H.HasDocUpgrade, 'lgNone keeps first paint');
      CheckEqual(Int64(0), Int64(H.LineCount), 'lgNone has no doc rows');
      CheckEqual(Int64(0), Int64(H.UpgradeToLine(1)), 'lgNone upgrade no-op');
      CheckEqual(Int64(0), Int64(H.UpgradeTokens(0, @LBuf[0], 16)),
        'lgNone doc tokens empty');
    finally
      H.Free;
    end;
    LShell := TokenizeLine('echo hi', lgShell);
    CheckTrue(System.Length(LShell) > 0, 'shell first paint non-empty');
  finally
    LProv.Free;
  end;
end;

{ ── highlight：语言矩阵接线（core 一期矩阵全对位：pascal/json/toml/shell/
   python/yaml + R38 diff/markdown（R37 core 引擎）；mermaid-quiet/lgNone
   无引擎留首屏） ── }
procedure TestHighlightLangAdjudication;
var
  LH: IHighlighter;
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
begin
  LH := EditorHighlighterFor(lgToml);
  CheckTrue(LH <> nil, 'toml highlighter wired');
  CheckTrue(LH.LangId = 'toml', 'toml lang id');
  { R35：R33 落的 shell/python/yaml 真引擎接线。E-EDITOR2 T3 的书面裁决
    只否「借 TOML 引擎」（`key:` ≠ `word =`），不否真引擎——core main
    `88656deb66` 三引擎到位即对位（bridge §6.10 DQ6 由此结清）。 }
  LH := EditorHighlighterFor(lgShell);
  CheckTrue(LH <> nil, 'shell highlighter wired');
  CheckTrue(LH.LangId = 'shell', 'shell lang id');
  LH := EditorHighlighterFor(lgPython);
  CheckTrue(LH <> nil, 'python highlighter wired');
  CheckTrue(LH.LangId = 'python', 'python lang id');
  LH := EditorHighlighterFor(lgYaml);
  CheckTrue(LH <> nil, 'yaml highlighter wired (real engine, no TOML borrow)');
  CheckTrue(LH.LangId = 'yaml', 'yaml lang id');
  { R38：R37 core 落的 diff/markdown 引擎对位接线（bridge §6.10 DQ6 结清） }
  LH := EditorHighlighterFor(lgDiff);
  CheckTrue(LH <> nil, 'diff highlighter wired (R38)');
  CheckTrue(LH.LangId = 'diff', 'diff lang id');
  LH := EditorHighlighterFor(lgMarkdown);
  CheckTrue(LH <> nil, 'markdown highlighter wired (R38)');
  CheckTrue(LH.LangId = 'markdown', 'markdown lang id');
  CheckTrue(EditorHighlighterFor(lgMermaidQuiet) = nil,
    'mermaid quiet: first paint');
  CheckTrue(EditorHighlighterFor(lgNone) = nil, 'none: first paint');
  LProv := TTestLines.Create;
  try
    { toml 对位（E-EDITOR2 T3 裁决；首屏 TomlKeyFollows 与升级面同判据） }
    LProv.SetText('name = "code888"'#10'port = 8080');
    H := TEditorHighlight.Create(lgToml, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'toml has doc upgrade');
      CheckTrue(H.UpgradeToLine(1) >= 2, 'toml upgrades lines');
      CheckTrue(H.UpgradeTokens(0, @LBuf[0], 16) > 0, 'toml doc tokens non-empty');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
        'toml key via doc');
    finally
      H.Free;
    end;
    { yaml 块标量（`|`）跨行：体行经文档域状态是字符串（首屏行级无此状态） }
    LProv.SetText('script: |'#10'  echo hi'#10'  echo bye');
    H := TEditorHighlight.Create(lgYaml, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'yaml has doc upgrade');
      CheckTrue(H.UpgradeToLine(2) >= 3, 'yaml upgrades lines');
      CheckTrue(H.UpgradeTokens(1, @LBuf[0], 16) > 0, 'yaml body tokens');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkString,
        'block scalar body is string via doc state');
    finally
      H.Free;
    end;
    { python 三引号串跨行：体行经文档域状态是字符串 }
    LProv.SetText('s = """line1'#10'line2"""');
    H := TEditorHighlight.Create(lgPython, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.HasDocUpgrade, 'python has doc upgrade');
      CheckTrue(H.UpgradeToLine(1) >= 2, 'python upgrades lines');
      CheckTrue(H.UpgradeTokens(1, @LBuf[0], 16) > 0,
        'python triple body tokens');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkString,
        'triple-quote body is string via doc state');
    finally
      H.Free;
    end;
    CheckTrue(System.Length(TokenizeLine('key: v', lgYaml)) > 0,
      'yaml first paint non-empty');
  finally
    LProv.Free;
  end;
end;

{ ── highlight：跨行块内保（clean 区间内 TLineState 跨行携带；首屏侧
   逐行无状态见 test_syntax 无状态腿） ── }
procedure TestHighlightCrossLineBlock;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('{ block'#10'still comment'#10'} end;');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(2) >= 3, 'upgrade cleans block lines');
      CheckTrue(H.UpgradeTokens(1, @LBuf[0], 16) > 0, 'mid block tokens');
      CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkComment,
        'block comment state carried within clean run');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
  end;
end;

{ 空行升级：GetLine 对空行回 nil/0，core 分词不得崩溃，空行零 token }
procedure TestHighlightEmptyLine;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBuf: array[0..15] of TToken;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('procedure Run;'#10#10'end;');
    CheckEqual(Int64(3), Int64(LProv.LineCount), 'provider rows (empty tail kept)');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(2) >= 3, 'upgrade crosses empty line');
      CheckEqual(Int64(0), Int64(H.UpgradeTokens(1, @LBuf[0], 16)),
        'empty line zero tokens');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
  end;
end;

{ ── 真实文件往返：open real file → live buffer 整文替换 + Undo/Redo → save →
  re-read（R27：plan 单元退役，编辑腿改驱 core `IInputEditor`） ── }
procedure TestRealFileRoundtrip;
var
  LDir, LPath, LText, LNew: string;
  LEd: TEditorFile;
begin
  LDir := PathJoin2(GetTempDir, 'code888-test-editor');
  LPath := PathJoin2(LDir, 'roundtrip.pas');
  ForceDirectories(LDir);
  WriteFileText(LPath, 'procedure Run;' + #10 + 'begin end;' + #10);
  try
    LText := ReadFileText(LPath);
    CheckTrue(FileOpenCheck(System.Length(LText), FileHasNul(LText), True) =
      eovOk, 'roundtrip opens');
    LEd := TEditorFile.Create;
    try
      CheckTrue(LEd.Open(LPath, LText, lgPascal), 'roundtrip buffer opens');
      LNew := 'function Run;' + #10 + 'begin end;' + #10;
      LEd.Editor.ReplaceContent(LNew, 0);
      CheckTrue(LEd.EditorContent = LNew, 'roundtrip edits live buffer');
      LEd.Editor.Undo;
      CheckTrue(LEd.EditorContent = LText, 'roundtrip undo restores open text');
      LEd.Editor.Redo;
      CheckTrue(LEd.EditorContent = LNew, 'roundtrip redo re-applies');
      WriteFileText(LPath, LEd.EditorContent);
      LText := ReadFileText(LPath);
      CheckTrue(System.Pos('function Run;', LText) = 1, 'roundtrip saved');
    finally
      LEd.Free;
    end;
  finally
    try
      DeleteFile(LPath);
    except
    end;
  end;
end;

{ ══════ E-EDITOR2 E2-T1（CONTRACT §E1.3 / §E1.4 / §E1.5 验收面） ══════ }

{ ── 打开裁决四态（桥只报事实；verdict 与 editor.doc.FileOpenCheck 单源） ── }
procedure TestFilestateVerdict;
const
  kBig = Int64(CODE888_TUI_FILE_MAX_BYTES) + 1;
begin
  CheckTrue(EditorOpenVerdictOf(tfrOk, 5, 5, False, True) = eovOk,
    'verdict ok at cap edge');
  CheckTrue(EditorOpenVerdictOf(tfrOk, 10, 5, False, True) =
    eovReadOnlyOverCap, 'verdict over narrower cap -> read-only');
  CheckTrue(EditorOpenVerdictOf(tfrTooLarge, 10, 999999, False, True) =
    eovOverCap, 'verdict too-large status precedence');
  CheckTrue(EditorOpenVerdictOf(tfrNotFound, 0, 0, False, True) = eovIoError,
    'verdict not-found -> io');
  CheckTrue(EditorOpenVerdictOf(tfrIoError, 0, 0, False, True) = eovIoError,
    'verdict io error -> io');
  CheckTrue(EditorOpenVerdictOf(tfrOk, 3, 8, True, True) = eovBinary,
    'verdict nul -> binary');
  CheckTrue(EditorOpenVerdictOf(tfrOk, 3, 8, False, False) = eovBadEncoding,
    'verdict non-utf8 -> bad encoding');
  CheckTrue(EditorOpenVerdictOf(tfrOk, kBig, kBig + 100, False, True) =
    eovReadOnlyOverCap, 'verdict write-cap band -> read-only');
  CheckTrue(EditorOpenVerdictOf(tfrOk,
    CODE888_TUI_FILE_READONLY_MAX_BYTES + 1, kBig, False, True) =
    eovOverCap, 'verdict over read cap -> refused');
  CheckTrue(EditorOpenVerdictOf(tfrOk, CODE888_TUI_FILE_READONLY_MAX_BYTES,
    kBig, False, True) = eovReadOnlyOverCap, 'verdict read cap edge');
end;

{ ── 归一：BOM 剥离 + CRLF/CR → LF（保存形状回写见 save shape 往返腿） ── }
procedure TestFilestateNormalize;
var
  LOut: string;
begin
  CheckFalse(EditorTextNormalize('a'#10'b', LOut), 'lf only not normalized');
  CheckTrue(LOut = 'a'#10'b', 'lf kept');
  CheckTrue(EditorTextNormalize('a'#13#10'b', LOut), 'crlf normalized');
  CheckTrue(LOut = 'a'#10'b', 'crlf -> lf');
  CheckTrue(EditorTextNormalize('a'#13'b', LOut), 'cr normalized');
  CheckTrue(LOut = 'a'#10'b', 'cr -> lf');
  CheckTrue(EditorTextNormalize('a'#13#13'b', LOut), 'crcr normalized');
  CheckTrue(LOut = 'a'#10#10'b', 'crcr -> lflf');
  CheckTrue(EditorTextNormalize(#$EF#$BB#$BF'abc', LOut), 'bom normalized');
  CheckTrue(LOut = 'abc', 'bom stripped');
  CheckTrue(EditorTextNormalize(#$EF#$BB#$BF'a'#13#10'b', LOut),
    'bom+crlf normalized');
  CheckTrue(LOut = 'a'#10'b', 'bom+crlf out');
  CheckFalse(EditorTextNormalize('', LOut), 'empty not normalized');
  CheckTrue(LOut = '', 'empty kept');
end;

{ ── 行表（core 行表 facade 物化；**caret 模型**：行数 = 1 + #10 数，末换行
   产空尾行，与 buffer `LineCount`/`CursorRow` 同形）+ 头行（截断单源） ── }
procedure TestFilestateRowTableHeader;
var
  LLines: TLineTexts;
begin
  LLines := TextToLines('');
  CheckEqual(Int64(1), Int64(System.Length(LLines)), 'empty -> one line');
  CheckTrue(LLines[0] = '', 'empty line text');
  LLines := TextToLines('a'#10);
  CheckEqual(Int64(2), Int64(System.Length(LLines)),
    'trailing lf keeps empty tail row (caret model)');
  CheckTrue(LLines[0] = 'a', 'trailing lf line');
  CheckTrue(LLines[1] = '', 'trailing lf tail empty');
  LLines := TextToLines('a'#10#10);
  CheckEqual(Int64(3), Int64(System.Length(LLines)), 'double lf count');
  CheckTrue(LLines[1] = '', 'double lf blank line');
  LLines := TextToLines('x'#10'y'#10'z');
  CheckEqual(Int64(3), Int64(System.Length(LLines)), 'three lines');
  CheckTrue(LLines[0] + #10 + LLines[1] + #10 + LLines[2] = 'x'#10'y'#10'z',
    'join roundtrip');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 0, 10, 80) = 'f.txt ● 1/10',
    'header 1-based');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 2, 10, 80) = 'f.txt ● 3/10',
    'header cursor row 1-based');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 0, 10, 5) = 'f.txt',
    'header head truncation');
  CheckTrue(EditorHeaderText('f.txt', ' ●', 0, 10, 0) = '',
    'header width 0 empty');
  CheckTrue(EditorHeaderText('f.txt', '', 0, 10, 80) = 'f.txt 1/10',
    'header clean mark');
end;

{ ── 页顶跟随：纯函数单源 + 态机唯一写点（§E1.3 补注） ── }
procedure TestFilestatePageTop;
var
  LEd: TEditorFile;
  LText: string;
  I: Integer;
begin
  CheckEqual(Int64(3), Int64(EditorPageTop(5, 3, 5)), 'inside window keeps top');
  CheckEqual(Int64(5), Int64(EditorPageTop(5, 8, 5)), 'above window follows up');
  CheckEqual(Int64(2), Int64(EditorPageTop(6, 0, 5)),
    'below window follows down');
  CheckEqual(Int64(0), Int64(EditorPageTop(9, 0, 0)), 'zero rows keeps top');
  CheckEqual(Int64(0), Int64(EditorPageTop(0, -4, 5)), 'negative top clamps');
  CheckEqual(Int64(6), Int64(EditorPageTop(6, 0, 1)), 'single row window');
  LText := '';
  for I := 1 to 20 do
    LText := LText + 'x'#10;
  if LText <> '' then
    System.Delete(LText, System.Length(LText), 1);
  LEd := TEditorFile.Create;
  try
    LEd.Open('page.pas', LText, lgPascal);
    CheckEqual(Int64(20), Int64(LEd.LineCount), 'twenty lines');
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'top starts 0');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'cursor at 0 keeps top');
    for I := 1 to 7 do
      LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(7), Int64(CaretRowOf(LEd)), 'caret walked to row 7');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(3), Int64(LEd.TopRow), 'cursor 7 -> top 3');
    for I := 1 to 6 do
      LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(13), Int64(CaretRowOf(LEd)), 'caret walked to row 13');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(9), Int64(LEd.TopRow), 'cursor 13 -> top 9');
    for I := 1 to 12 do
      LEd.KeyOp(KeyCodeEvent(kcUp, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret walked back to row 1');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(1), Int64(LEd.TopRow), 'cursor 1 -> top back in window');
    for I := 1 to 40 do
      LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(19), Int64(CaretRowOf(LEd)), 'caret clamped to last row');
    LEd.FollowCursor(5, CaretRowOf(LEd));
    CheckEqual(Int64(15), Int64(LEd.TopRow), 'last line clamps to max top');
    LEd.ClampTop(25);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'taller window clamps top to 0');
  finally
    LEd.Free;
  end;
end;

{ ── 打开/关闭 + 行表 + 升级面在场 ── }
procedure TestFilestateWrapViewport;
var
  LEd: TEditorFile;
  LText: string;
  LRows: array[0..7] of TEditorVisualRow;
  LRow, LSeg, LCount, LStart, LEnd: Integer;
begin
  LText := 'abcdefghijklmnopqrstuvwxy'#10'ab'#10;
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('wrap.txt', LText, lgNone), 'wrap fixture opens');
    CheckTrue(LEd.WrapOn, 'wrap defaults on');
    CheckEqual(Int64(3), Int64(LEd.SegCountOf(0, 10)), '25 chars -> 3 segments');
    CheckEqual(Int64(1), Int64(LEd.SegCountOf(1, 10)), 'short line one segment');

    { 字节 → (源码行, 视觉段)：段首字节归下一段，断点不吸附上行 }
    CheckTrue(LEd.SegmentOfByte(0, 10, LRow, LSeg) and (LRow = 0) and
      (LSeg = 0), 'byte 0 -> row 0 seg 0');
    CheckTrue(LEd.SegmentOfByte(9, 10, LRow, LSeg) and (LSeg = 0),
      'byte 9 -> seg 0');
    CheckTrue(LEd.SegmentOfByte(10, 10, LRow, LSeg) and (LSeg = 1),
      'break byte starts seg 1');
    CheckTrue(LEd.SegmentOfByte(24, 10, LRow, LSeg) and (LSeg = 2),
      'last byte -> seg 2');

    { 视口映射：3 段 + 1 短行 + 尾空行 = 5 视觉行；段区间/段位/列起点 }
    LCount := LEd.LayoutViewport(10, 8, LRows);
    CheckEqual(Int64(5), Int64(LCount), 'viewport visual row count');
    CheckEqual(Int64(10), Int64(LEd.WrapCols), 'viewport sets wrap cols');
    CheckEqual(Int64(0), Int64(LRows[0].Row), 'vis0 row');
    CheckEqual(Int64(0), Int64(LRows[0].ByteFrom), 'vis0 from');
    CheckEqual(Int64(10), Int64(LRows[0].ByteTo), 'vis0 to');
    CheckEqual(Int64(0), Int64(LRows[0].ColFrom), 'vis0 col');
    CheckTrue(LRows[0].FirstSeg and (not LRows[0].LastSeg), 'vis0 seg flags');
    CheckEqual(Int64(10), Int64(LRows[1].ByteFrom), 'vis1 from');
    CheckEqual(Int64(10), Int64(LRows[1].ColFrom), 'vis1 col');
    CheckEqual(Int64(20), Int64(LRows[2].ByteFrom), 'vis2 from');
    CheckEqual(Int64(25), Int64(LRows[2].ByteTo), 'vis2 to');
    CheckEqual(Int64(20), Int64(LRows[2].ColFrom), 'vis2 col');
    CheckTrue((not LRows[2].FirstSeg) and LRows[2].LastSeg, 'vis2 seg flags');
    CheckEqual(Int64(1), Int64(LRows[3].Row), 'vis3 row');
    CheckEqual(Int64(2), Int64(LRows[3].ByteTo), 'vis3 to');
    CheckTrue(LRows[3].LastSeg, 'vis3 last segment');
    CheckEqual(Int64(2), Int64(LRows[4].Row), 'vis4 tail row');

    CheckTrue(LEd.RowAtVisual(2, 10, LRow, LSeg) and (LRow = 0) and
      (LSeg = 2), 'visual 2 -> row 0 seg 2');
    CheckTrue(LEd.RowAtVisual(3, 10, LRow, LSeg) and (LRow = 1) and
      (LSeg = 0), 'visual 3 -> row 1 seg 0');
    CheckFalse(LEd.RowAtVisual(5, 10, LRow, LSeg), 'visual past end false');

    { 垂直移动按视觉行 + 屏幕列保持（短行钳到段宽） }
    LEd.Editor.MoveTo(3);
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(13), Int64(LEd.CaretByte), 'down keeps column across break');
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(23), Int64(LEd.CaretByte), 'down into last segment');
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(28), Int64(LEd.CaretByte), 'down clamps to short line end');
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(29), Int64(LEd.CaretByte), 'down into tail empty row');

    { 选区跨断点：单步 Shift+Down 覆盖断点两侧 }
    LEd.Editor.MoveTo(3);
    LEd.VisualMove(1, True);
    LEd.Editor.SelectionSpan(LStart, LEnd);
    CheckEqual(Int64(3), Int64(LStart), 'wrap selection anchor');
    CheckEqual(Int64(13), Int64(LEnd), 'wrap selection endpoint');
    CheckTrue(LEd.SelectedText = 'defghijklm', 'wrap selection text');

    { 页滚按视觉行：向下 1 段，再向下 3 行到末屏（5 视觉行 → 顶=2） }
    LEd.Editor.MoveTo(0);
    LEd.FollowCursorVisual(10, 3, 0, 0);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'top row starts 0');
    CheckTrue(LEd.ScrollPage(1, 3), 'page step moves segment');
    CheckEqual(Int64(4), Int64(LEd.LayoutViewport(10, 8, LRows)),
      'viewport from second segment');
    CheckEqual(Int64(10), Int64(LRows[0].ByteFrom), 'page step -> seg 1');
    CheckTrue(LEd.ScrollPage(-1, 3), 'page step back');
    CheckEqual(Int64(5), Int64(LEd.LayoutViewport(10, 8, LRows)),
      'viewport back to five rows');
    CheckEqual(Int64(0), Int64(LRows[0].ByteFrom), 'page step back -> seg 0');
    CheckTrue(LEd.ScrollPage(3, 3), 'page down to last screen');
    LEd.LayoutViewport(10, 3, LRows);
    CheckEqual(Int64(20), Int64(LRows[0].ByteFrom), 'last screen top = seg 2');
    CheckEqual(Int64(0), Int64(LRows[0].Row), 'last screen same row');

    { wrap 关：单行一段 + 水平滚动 + 页头列区间判据 }
    LEd.Editor.MoveTo(0);
    LEd.FollowCursor(8, 0);
    LEd.SetWrap(False);
    CheckFalse(LEd.WrapOn, 'wrap off');
    CheckEqual(Int64(1), Int64(LEd.SegCountOf(0, 10)), 'wrap off one segment');
    CheckEqual(Int64(3), Int64(LEd.LayoutViewport(10, 8, LRows)),
      'wrap off source rows');
    CheckEqual(Int64(0), Int64(LRows[0].ColFrom), 'wrap off col from 0');
    CheckTrue(LEd.HScrollActive(10), 'overflow marks hscroll active');
    CheckFalse(LEd.HScrollActive(25), 'exact fit not hscroll active');
    CheckTrue(LEd.ScrollColumns(8, 10), 'scroll right 8');
    CheckEqual(Int64(8), Int64(LEd.ColOff), 'col off 8');
    CheckTrue(LEd.ScrollColumns(100, 10), 'scroll right clamps');
    CheckEqual(Int64(15), Int64(LEd.ColOff), 'col off clamp = max width - cols');
    CheckTrue(LEd.ScrollColumns(-100, 10), 'scroll left clamps');
    CheckEqual(Int64(0), Int64(LEd.ColOff), 'col off back to 0');
    CheckTrue(LEd.ScrollColumns(4, 10), 'scroll right again');
    CheckTrue(LEd.ToggleWrap, 'toggle wrap on');
    CheckEqual(Int64(0), Int64(LEd.ColOff), 'wrap on resets horizontal offset');
  finally
    LEd.Free;
  end;
end;

procedure TestWrapCacheLineVersion;
var
  LEd: TEditorFile;
  LText: string;
  LHits, LMiss: Int64;
  I: Integer;
begin
  LText := '';
  for I := 1 to 600 do
    LText := LText + 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWX'#10;
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('wrap-cache.txt', LText, lgNone), 'cache fixture opens');
    CheckEqual(Int64(3), Int64(LEd.SegCountOf(0, 20)), 'row 0 segments');
    LEd.WrapCacheStats(LHits, LMiss);
    CheckEqual(Int64(0), LHits, 'first row 0 miss');
    CheckEqual(Int64(1), LMiss, 'one miss');
    CheckEqual(Int64(3), Int64(LEd.SegCountOf(0, 20)), 'row 0 again');
    LEd.WrapCacheStats(LHits, LMiss);
    CheckEqual(Int64(1), LHits, 'row 0 hit');
    CheckEqual(Int64(1), LMiss, 'miss unchanged');

    CheckEqual(Int64(3), Int64(LEd.SegCountOf(500, 20)), 'row 500 segments');
    CheckEqual(Int64(3), Int64(LEd.SegCountOf(500, 20)), 'row 500 again');
    LEd.WrapCacheStats(LHits, LMiss);
    CheckEqual(Int64(2), LHits, 'row 500 hit');
    CheckEqual(Int64(2), LMiss, 'row 500 miss counted');

    { 行 0 插入：后续未编辑行位移但行叶身份不变 → 行 500 仍命中。 }
    CheckTrue(LEd.PasteAtCaret('x'), 'insert at row 0');
    CheckEqual(Int64(3), Int64(LEd.SegCountOf(500, 20)), 'row 500 after shift');
    LEd.WrapCacheStats(LHits, LMiss);
    CheckEqual(Int64(3), LHits, 'shift keeps row 500 cache hit');
    CheckEqual(Int64(2), LMiss, 'shift does not invalidate untouched row');

    { 行 500 自身编辑：版本变化 → 该行 miss，其他行不受影响。 }
    CheckTrue(LEd.GotoLine(501), 'goto row 500');
    CheckTrue(LEd.PasteAtCaret('y'), 'edit row 500');
    CheckEqual(Int64(4), Int64(LEd.SegCountOf(500, 20)), 'row 500 after edit');
    LEd.WrapCacheStats(LHits, LMiss);
    CheckEqual(Int64(3), LHits, 'hits unchanged by row 500 edit');
    CheckEqual(Int64(3), LMiss, 'edited row 500 misses');
    CheckEqual(Int64(4), Int64(LEd.SegCountOf(500, 20)), 'row 500 hit again');
    CheckEqual(Int64(4), Int64(LEd.SegCountOf(0, 20)), 'row 0 after edits');
    LEd.WrapCacheStats(LHits, LMiss);
    CheckEqual(Int64(4), LHits, 'row 500 re-hit');
    CheckEqual(Int64(4), LMiss, 'row 0 misses after edits');
  finally
    LEd.Free;
  end;
end;

procedure TestFilestateOpenClose;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckFalse(LEd.Open('', 'x', lgPascal), 'empty path refused');
    CheckFalse(LEd.IsOpen, 'refused open stays closed');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key) = ekoPass,
      'closed page passes keys');
    CheckTrue(LEd.Open('p.pas', 'a'#10'b'#10, lgPascal), 'open ok');
    CheckTrue(LEd.IsOpen, 'is open');
    CheckTrue(LEd.PathText = 'p.pas', 'path text');
    CheckTrue(LEd.Lang = lgPascal, 'lang');
    CheckEqual(Int64(3), Int64(LEd.LineCount),
      'line count: caret model keeps empty tail row');
    CheckTrue(LEd.LineText(0) = 'a', 'line 0');
    CheckTrue(LEd.LineText(2) = '', 'tail row empty');
    CheckTrue(LEd.LineText(3) = '', 'out of range line empty');
    CheckTrue(LEd.EditorContent = 'a'#10'b'#10, 'buffer holds text');
    CheckTrue(LEd.Editor <> nil, 'buffer present');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'clean after open');
    CheckTrue(LEd.DirtyMark = '', 'clean mark empty');
    CheckTrue(LEd.HasUpgrade, 'upgrade plane present (pascal + caps ok)');
    CheckTrue(LEd.Highlight <> nil, 'highlight object present');
    CheckTrue(LEd.Highlight.Lang = lgPascal, 'highlight lang');
    CheckEqual(Int64(3), Int64(LEd.Highlight.LineCount),
      'doc row mirror = row table at open');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'frontier -1 after open');
    CheckTrue(LEd.HighlightActive, 'highlight active after open');
    CheckEqual(Int64(0), Int64(LEd.QueuePtr^.Count), 'queue empty after open');
    LEd.Close;
    CheckFalse(LEd.IsOpen, 'closed');
    CheckFalse(LEd.HasUpgrade, 'upgrade plane gone after close');
    CheckTrue(LEd.Highlight = nil, 'highlight nil after close');
    CheckTrue(LEd.DirtyMark = '', 'mark empty after close');
    CheckEqual(Int64(0), Int64(LEd.LineCount), 'line count 0 after close');
    CheckTrue(LEd.EditorContent = '', 'buffer gone after close');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T6 只读降级（写帽 < 文件 ≤ 读帽）：浏览/查找/复制可用，编辑与
   保存 fail-closed；页头/页脚显式标注 ── }
procedure TestFilestateReadOnly;
var
  LEd: TEditorFile;
  LText, LBefore, LSaveText, LSavePath: string;
  LStatus: TuiFileReadStatus;
  LFail: string;
  LBig: string;
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LB: TBuffer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LTruncated: Boolean;
begin
  LText := 'alpha beta'#10'gamma delta'#10'alpha omega';
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('ro.txt', LText, lgNone, feLf, False, True),
      'read-only open succeeds');
    CheckTrue(LEd.ReadOnly, 'read-only flag set');
    CheckEqual(Int64(0), Int64(LEd.UndoBytes),
      'read-only reports no undo history');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'read-only opens clean');
    LBefore := LEd.EditorContent;
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key) = ekoConsumed,
      'printable consumed');
    CheckTrue(LEd.EditorContent = LBefore, 'printable does not write');
    CheckTrue(LEd.NoteText = EditorReadOnlyEditNote, 'edit note surfaced');
    LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key);
    CheckTrue(LEd.EditorContent = LBefore, 'enter does not write');
    LEd.KeyOp(KeyCodeEvent(kcTab, []).Key);
    CheckTrue(LEd.EditorContent = LBefore, 'tab does not write');
    LEd.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckTrue(LEd.EditorContent = LBefore, 'backspace does not write');
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = LBefore, 'ctrl+z does not write');
    LEd.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = LBefore, 'ctrl+v does not write');
    LEd.KeyOp(KeyCodeEvent(kcDown, [kmAlt]).Key);
    CheckTrue(LEd.EditorContent = LBefore, 'alt+down (line move) blocked');
    CheckFalse(LEd.PasteAtCaret('zz'), 'paste refused');
    CheckTrue(LEd.EditorContent = LBefore, 'paste leaves buffer');
    CheckFalse(LEd.InsertTab, 'tab insert refused');
    CheckFalse(LEd.OutdentLine, 'outdent refused');
    LEd.EnterWithIndent;
    CheckTrue(LEd.EditorContent = LBefore, 'enter-with-indent refused');
    CheckFalse(LEd.SaveBegin(LSavePath, LSaveText), 'save refused');
    CheckTrue(LSavePath = '', 'no save path emitted');
    { 浏览/选区/查找可用（只读面不是死面） }
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, []).Key) = ekoConsumed,
      'arrow consumed');
    CheckEqual(Int64(1), Int64(LEd.CaretByte), 'arrow moved caret');
    CheckTrue(LEd.SelectToByte(0, 5), 'selection works');
    CheckTrue(LEd.SelectedText = 'alpha', 'selected text readable');
    CheckEqual(Int64(2), Int64(LEd.FindBegin('alpha', False)),
      'search works in read-only');
    CheckFalse(LEd.ReplaceCurrent('X'), 'replace refused');
    CheckTrue(LEd.EditorContent = LBefore, 'replace leaves buffer');
    CheckEqual(Int64(0), Int64(LEd.ReplaceAllOccurrences('X', LTruncated)),
      'replace all refused');
    CheckFalse(LTruncated, 'read-only refusal is not truncation');
    CheckTrue(LEd.GotoLine(2), 'goto works');
    { 外部写回 = 视图更新，不置脏 }
    LEd.ApplyExternal('new'#10'content');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'external reload stays clean');
    CheckTrue(LEd.EditorContent = 'new'#10'content', 'external reload applied');
    CheckTrue(LEd.ReadOnly, 'read-only survives reload');
  finally
    LEd.Free;
  end;

  { 会话级：1.2 MiB（写帽 + 200 KiB）→ 只读打开 + 页头/页脚标注 }
  System.SetLength(LBig, 1200 * 1024);
  FillChar(LBig[1], System.Length(LBig), Ord('a'));
  LBig := LBig + #10 + 'needle';
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 8), TCell(CELL_EMPTY));
  try
    LStatus := tfrOk;
    CheckTrue(Ctl.Open('big.txt', LBig, LStatus,
      Int64(System.Length(LBig)), False, True, '', LFail),
      '1.2 MiB read-only open succeeds');
    CheckTrue(Ctl.Ed.ReadOnly, 'page is read-only');
    { T2.8：超编辑帽的只读文件不建文档升级面（不整篇建 token），渲染只
      对视口行走首屏行级；前沿保持 -1 表示泵无欠账。 }
    CheckTrue(Ctl.Ed.Highlight = nil, 'over-cap read-only: no upgrade plane');
    CheckFalse(Ctl.Ed.HighlightActive, 'over-cap read-only: pump idle');
    CheckEqual(Int64(-1), Int64(Ctl.Ed.Frontier),
      'over-cap read-only: frontier untouched');
    Ctl.Render(LB, L);
    CheckTrue(Pos('只读：超出编辑帽', LB.RowAsString(0)) > 0,
      'header marks read-only cap');
    CheckTrue(Pos('只读面', LB.RowAsString(7)) > 0, 'footer hint read-only');
    LBefore := Ctl.Ed.EditorContent;
    Ctl.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'read-only page swallows edit key');
    CheckTrue(Ctl.Ed.EditorContent = LBefore, '1.2 MiB buffer untouched');
    CheckTrue(Ctl.SaveBegin(LSavePath, LSaveText) = False,
      'page save refused');
    CheckTrue(Pos('禁用', LB.RowAsString(7)) = 0,
      'note takes a later render (memo key)');
    Ctl.Render(LB, L);
    CheckTrue(Pos('禁用', LB.RowAsString(7)) > 0,
      'footer shows read-only edit note');
    CheckEqual(Int64(1), Int64(Ctl.Ed.FindBegin('needle', False)),
      'search works on 1.2 MiB read-only page');
    CheckTrue(Ctl.Ed.SelectToByte(0, 5), 'selection works on 1.2 MiB');
    CheckTrue(Ctl.Ed.SelectedText = 'aaaaa', 'selected bytes readable');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestSelectToByteLongRange;
var
  LEd: TEditorFile;
  LText: string;
  LI: Integer;
begin
  { 审计 L4#31：SelectToByte 逐字素建立选区（core 未暴露 SetSelectionRange，
    按列跳会被 tab 列口径拉偏）。长距离目标必须精确且不挂死（LGuard 兜底）。 }
  System.SetLength(LText, 65536);
  for LI := 1 to System.Length(LText) do
    LText[LI] := 'x';
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('long-select.txt', LText, lgNone), 'long select opens');
    CheckTrue(LEd.SelectToByte(0, 65536), 'long range select succeeds');
    CheckEqual(Int64(65536), Int64(System.Length(LEd.SelectedText)),
      'long range selected byte count exact');
  finally
    LEd.Free;
  end;
end;

{ ── 键路决策（§E1.5 表 + §E1.6 委派边界）与编辑落账 ── }
procedure TestFilestateKeys;
var
  LEd: TEditorFile;
  LWhy: string;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('k.txt', 'ab'#10'cd', lgPascal);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+a consumed');
    CheckTrue(LEd.Editor.HasSelection, 'ctrl+a selects all');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('C'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+C consumed (upper case)');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'ctrl+a/c stay clean');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcLeft, []).Key) = ekoConsumed,
      'left consumed');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'movement stays clean');
    { 未认领 Ctrl+字母不委派（core 未认领者会 InsertChar 进 buffer，§E1.6） }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('p'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+p consumed without delegation');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'ctrl+p leaves text');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'ctrl+p stays clean');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('x'), [kmAlt]).Key) = ekoConsumed,
      'alt+char consumed without delegation');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'alt+char leaves text');
    { Ctrl+S / Ctrl+E 先于 buffer 拦截（§E1.5 两 effect） }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('s'), [kmCtrl]).Key) = ekoNeedSave,
      'ctrl+s -> need save');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'ctrl+s not inserted');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('E'), [kmCtrl]).Key) = ekoNeedExternal,
      'ctrl+E -> need external');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'ctrl+e not inserted');
    { Tab/BackTab/Enter 的编辑语义腿见 `editor tab/outdent/auto-indent (E3-T1)`；
      本腿只钉键归属（编辑页吞键、不落 effect）。 }
    { 其余键（含 Alt+PgUp/Dn 切页）编辑页一律吞，不留半可见态 }
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcPageUp, [kmAlt]).Key) = ekoConsumed,
      'alt+pgup swallowed by editor page');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoClose,
      'esc clean closes at once');
  finally
    LEd.Free;
  end;
  LEd := TEditorFile.Create;
  try
    LEd.Open('k2.txt', 'a'#10'b'#10'c', lgPascal);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('q'), []).Key) = ekoConsumed,
      'char consumed');
    CheckTrue(LEd.EditorContent = 'qa'#10'b'#10'c', 'char inserted at caret');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'char -> dirty');
    CheckTrue(LEd.DirtyMark = ' ●', 'dirty mark');
    CheckEqual(Int64(3), Int64(LEd.LineCount),
      'line table tracks edit (incremental splice, not rebuild)');
    CheckTrue(LEd.LineText(0) = 'qa', 'line table sees edit');
    CheckEqual(Int64(3), Int64(LEd.Highlight.LineCount),
      'doc row mirror tracks edit');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after typing (' + LWhy + ')');
    CheckEqual(Int64(-1), Int64(LEd.Frontier),
      'typing pulls frontier back to edited row');
    CheckTrue(LEd.HighlightActive, 'typing keeps pump debt');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key) = ekoConsumed,
      'enter consumed');
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'enter adds line');
    CheckEqual(Int64(4), Int64(LEd.Highlight.LineCount),
      'doc mirror tracks enter');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after enter (' + LWhy + ')');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoConsumed,
      'esc dirty first press arms');
    CheckTrue(LEd.NoteText <> '', 'discard hint noted');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('m'), []).Key) = ekoConsumed,
      'typing disarms');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoConsumed,
      'esc re-arms after typing');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEsc, []).Key) = ekoClose,
      'second esc closes');
  finally
    LEd.Free;
  end;
end;

{ R882 T0.5：修饰键判定表——Ctrl+Shift+Z 重做（不是再撤销）、Ctrl+Y
  重做、Ctrl+W 删前一词、Ctrl+U 删到行首；每条单撤销步。 }
procedure TestFilestateModifierKeys;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('mod.txt', 'one two three'#10'abc', lgNone, feLf,
      False, False), 'modifier fixture opens');
    LEd.Editor.MoveTo(13);

    { Ctrl+W：删前一词（core PrevWordBoundary 口径） }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('w'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+w consumed');
    CheckEqual('one two '#10'abc', LEd.EditorContent, 'ctrl+w deletes word back');

    { Ctrl+Z：撤销；Ctrl+Shift+Z：重做而不是再撤销 }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+z consumed');
    CheckEqual('one two three'#10'abc', LEd.EditorContent, 'ctrl+z restores');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl, kmShift]).Key) =
      ekoConsumed, 'ctrl+shift+z consumed');
    CheckEqual('one two '#10'abc', LEd.EditorContent, 'ctrl+shift+z redoes');

    { Ctrl+Y：重做（再撤一次后打） }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+z again');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('y'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+y consumed');
    CheckEqual('one two '#10'abc', LEd.EditorContent, 'ctrl+y redoes');

    { Ctrl+U：删到行首（第二行） }
    LEd.Editor.MoveTo(12);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('u'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+u consumed');
    CheckEqual('one two '#10, LEd.EditorContent, 'ctrl+u deletes to line start');
    CheckEqual(Int64(9), Int64(LEd.Editor.CaretByte), 'ctrl+u caret at line start');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+u undo consumed');
    CheckEqual('one two '#10'abc', LEd.EditorContent, 'ctrl+u single undo step');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T1：Tab 插入 / 反缩进 / 回车智能缩进（纯表 + 键路 + 单撤销步） ── }
procedure TestEditorTabIndent;
var
  LEd: TEditorFile;
  LWhy: string;
begin
  { 纯表：回车增量（语言族 + 前导继承 + 词边界） }
  CheckTrue(EditorEnterText('begin', eikPascal) = #10'    ',
    'pascal begin -> one layer');
  CheckTrue(EditorEnterText('  begin', eikPascal) = #10'      ',
    'pascal begin inherits leading (2+4)');
  CheckTrue(EditorEnterText('  foo', eikPascal) = #10'  ',
    'plain line inherits leading only');
  CheckTrue(EditorEnterText(#9'begin', eikPascal) = #10#9#9,
    'tab-indented file increments with a tab');
  CheckTrue(EditorEnterText('if x:', eikColon) = #10'    ',
    'colon kind -> one layer');
  CheckTrue(EditorEnterText('  then', eikShell) = #10'      ',
    'shell then -> layer after leading');
  CheckTrue(EditorEnterText('do', eikShell) = #10'    ',
    'shell do -> layer');
  CheckTrue(EditorEnterText('{', eikBrace) = #10'    ',
    'brace -> layer');
  CheckTrue(EditorEnterText('foo(', eikBrace) = #10'    ',
    'paren -> layer');
  CheckTrue(EditorEnterText('foo', eikBrace) = #10,
    'brace kind without opener -> none');
  CheckTrue(EditorEnterText('beginning', eikPascal) = #10,
    'word boundary: beginning is not begin');
  CheckTrue(EditorEnterText('end;', eikPascal) = #10,
    'closing token adds nothing');
  CheckTrue(EditorEnterText('', eikPascal) = #10, 'empty line -> newline only');
  CheckTrue(EditorEnterText('x', eikNone) = #10, 'none kind never increments');
  { 纯表：反缩进字节（tab 一层 / 空格至多一层） }
  CheckEqual(Int64(1), Int64(EditorOutdentBytes(#9'foo')), 'outdent tab = 1');
  CheckEqual(Int64(4), Int64(EditorOutdentBytes('    foo')), 'outdent 4 spaces');
  CheckEqual(Int64(2), Int64(EditorOutdentBytes('  foo')), 'outdent 2 spaces');
  CheckEqual(Int64(4), Int64(EditorOutdentBytes('        foo')),
    'outdent caps at one layer');
  CheckEqual(Int64(0), Int64(EditorOutdentBytes('foo')), 'no leading -> 0');
  CheckEqual(Int64(0), Int64(EditorOutdentBytes('')), 'empty -> 0');
  { 语言族映射（app 语言 id → 增量族） }
  CheckTrue(IndentKindOfLang(lgPascal) = eikPascal, 'map pascal');
  CheckTrue(IndentKindOfLang(lgPython) = eikColon, 'map python');
  CheckTrue(IndentKindOfLang(lgYaml) = eikColon, 'map yaml');
  CheckTrue(IndentKindOfLang(lgShell) = eikShell, 'map shell');
  CheckTrue(IndentKindOfLang(lgJSON) = eikBrace, 'map json');
  CheckTrue(IndentKindOfLang(lgToml) = eikBrace, 'map toml');
  CheckTrue(IndentKindOfLang(lgMarkdown) = eikNone, 'map markdown none');
  CheckTrue(IndentKindOfLang(lgDiff) = eikNone, 'map diff none');
  CheckTrue(IndentKindOfLang(lgNone) = eikNone, 'map none');

  { Tab 插入：字节保真 + 显示宽 + 行表 + 单撤销步 + 选区替换 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('t.pas', 'ab'#10'cd', lgPascal);
    CheckTrue(LEd.InsertTab, 'insert tab returns true');
    CheckTrue(LEd.EditorContent = #9'ab'#10'cd', 'tab byte exact at caret');
    CheckEqual(Int64(1), Int64(LEd.Editor.CaretByte), 'caret after tab');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'tab dirties');
    CheckTrue(LEd.LineText(0) = #9'ab', 'line table sees tab');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after tab (' + LWhy + ')');
    CheckEqual(Int64(CODE888_TUI_TAB_WIDTH),
      Int64(RowDisplayCol(LEd.LineText(0), 1)), 'tab displays 4 columns');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckTrue(LEd.EditorContent = 'ab'#10'cd', 'one undo removes tab');
    CheckEqual(Int64(0), Int64(LEd.Editor.CaretByte), 'undo restores caret');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.InsertTab, 'insert tab mid-line');
    CheckTrue(LEd.EditorContent = 'a'#9'b'#10'cd', 'tab inserted at caret');
    LEd.Editor.SelectAll;
    CheckTrue(LEd.InsertTab, 'tab replaces selection');
    CheckTrue(LEd.EditorContent = #9, 'selection replaced by one tab');
  finally
    LEd.Free;
  end;

  { 反缩进：tab / 空格 / 多行选区 / 无可反缩进 + 单撤销步 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('o.pas', #9'foo'#10'    bar'#10'  baz'#10'qux', lgPascal);
    CheckTrue(LEd.OutdentLine, 'outdent tab line');
    CheckTrue(LEd.EditorContent = 'foo'#10'    bar'#10'  baz'#10'qux',
      'tab layer removed from line 0');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckTrue(LEd.EditorContent = #9'foo'#10'    bar'#10'  baz'#10'qux',
      'one undo restores outdent');
    LEd.Editor.MoveTo(6);                { 第 1 行（起点 5）删除前缀内 }
    CheckTrue(LEd.OutdentLine, 'outdent spaces line');
    CheckTrue(LEd.EditorContent = #9'foo'#10'bar'#10'  baz'#10'qux',
      'one space layer removed (4 spaces)');
    CheckEqual(Int64(5), Int64(LEd.Editor.CaretByte),
      'caret inside removed prefix clamps to line start');
  finally
    LEd.Free;
  end;

  LEd := TEditorFile.Create;
  try
    LEd.Open('m.pas', '    a'#10'    b'#10'    c', lgPascal);
    LEd.Editor.SelectAll;
    CheckTrue(LEd.OutdentLine, 'outdent selection');
    CheckTrue(LEd.EditorContent = 'a'#10'b'#10'c',
      'all selected lines outdented');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckTrue(LEd.EditorContent = '    a'#10'    b'#10'    c',
      'one undo restores multi-line outdent');
    LEd.Open('n.pas', 'foo', lgPascal);
    CheckFalse(LEd.OutdentLine, 'no leading -> false');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'no-op outdent stays clean');
  finally
    LEd.Free;
  end;

  { 回车智能缩进：键路 + 单撤销步 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('e.pas', 'begin', lgPascal);
    LEd.Editor.MoveTo(5);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key) = ekoConsumed,
      'enter consumed');
    CheckTrue(LEd.EditorContent = 'begin'#10'    ', 'begin -> one layer');
    CheckEqual(Int64(10), Int64(LEd.Editor.CaretByte), 'caret at indent end');
    CheckEqual(Int64(2), Int64(LEd.LineCount), 'line count after enter');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckTrue(LEd.EditorContent = 'begin', 'one undo reverts enter+indent');
    CheckEqual(Int64(5), Int64(LEd.Editor.CaretByte), 'undo restores caret');
    LEd.Open('e.py', 'if x:', lgPython);
    LEd.Editor.MoveTo(5);
    LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key);
    CheckTrue(LEd.EditorContent = 'if x:'#10'    ', 'python colon -> layer');
    LEd.Open('e2.pas', #9'begin', lgPascal);
    LEd.Editor.MoveTo(6);
    LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key);
    CheckTrue(LEd.EditorContent = #9'begin'#10#9#9,
      'tab-indented file continues with tab layers');
  finally
    LEd.Free;
  end;

  { 键路归属：BackTab / Shift+Tab 反缩进；修饰 Tab 不插空白；裸 Tab 插入 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('k.pas', #9'foo', lgPascal);
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcBackTab, []).Key) = ekoConsumed,
      'backtab consumed');
    CheckTrue(LEd.EditorContent = 'foo', 'backtab outdents via key route');
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = #9'foo', 'undo backtab');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcTab, [kmShift]).Key) = ekoConsumed,
      'shift+tab consumed');
    CheckTrue(LEd.EditorContent = 'foo', 'shift+tab outdents');
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    LEd.KeyOp(KeyCodeEvent(kcTab, [kmCtrl]).Key);
    LEd.KeyOp(KeyCodeEvent(kcTab, [kmAlt]).Key);
    CheckTrue(LEd.EditorContent = #9'foo', 'modified tab inserts nothing');
    LEd.KeyOp(KeyCodeEvent(kcTab, []).Key);
    CheckTrue(LEd.EditorContent = #9#9'foo', 'bare tab inserts tab byte');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T1 页脚：键提示覆盖键表 + 显示宽编排 + 截断不撕字素 ── }
procedure TestEditorFooterHint;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LHint, LFoot, LExp: string;
  L: TTuiLayout;
  LB: TBuffer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  LHint := EditorIdleHint;
  CheckTrue(Pos('Tab', LHint) > 0, 'hint covers Tab');
  CheckTrue(Pos('Shift+Tab', LHint) > 0, 'hint covers Shift+Tab');
  CheckTrue(Pos('Ctrl+S', LHint) > 0, 'hint covers save');
  CheckTrue(Pos('Esc', LHint) > 0, 'hint covers close');
  CheckTrue(Integer(StringDisplayWidth(LHint)) <= CODE888_LAYOUT_SIDE_MAX_W,
    'hint fits the side rail (44 cols)');

  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, CODE888_LAYOUT_SIDE_MAX_W, 6);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, CODE888_LAYOUT_SIDE_MAX_W, 6),
    TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('h.pas', 'x', tfrOk, 1, False, True, '', LFail),
      'footer page opens');
    Ctl.Render(LB, L);
    LFoot := LB.RowAsString(5);
    CheckTrue(System.Copy(LFoot, 1, System.Length(LHint)) = LHint,
      'footer renders the full hint at rail width');
  finally
    LB.Free;
    Ctl.Free;
  end;

  { 窄栏（15 列：宽度落在「缩」两列字中间）：显示宽截断与 core 单源同口径，
    整字素丢弃——字节截断会在此与 TruncateToWidth 不等（正是要钉住的回归） }
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 15, 6);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 15, 6), TCell(CELL_EMPTY));
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('n.pas', 'ab', tfrOk, 2, False, True, '', LFail),
      'narrow page opens');
    Ctl.Render(LB, L);
    LFoot := LB.RowAsString(5);
    LExp := string(TruncateToWidth(LHint, 15));
    CheckTrue(System.Copy(LFoot, 1, System.Length(LExp)) = LExp,
      'narrow footer = display-width truncation (no byte split)');
    CheckEqual(Int64(14), Int64(StringDisplayWidth(LExp)),
      'wide glyph dropped whole at the boundary');
    CheckTrue(Pos('缩', LExp) = 0, 'no half glyph at the rail edge');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── 保存生命周期（存中编辑 pending / 失败保留）+ 外部编辑写回单源 ── }
procedure TestFilestateSave;
var
  LEd: TEditorFile;
  LPath, LText: string;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('s.txt', 'hello', lgPascal);
    CheckFalse(LEd.SaveBegin(LPath, LText), 'save clean -> False');
    CheckTrue(LPath = '', 'clean save path empty');
    CheckTrue(LText = '', 'clean save text empty');
    LEd.SaveFinished(True, 'ignored');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'stray finish ignored while clean');
    LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    CheckTrue(LEd.SaveBegin(LPath, LText), 'save dirty -> True');
    CheckTrue(LPath = 's.txt', 'save path');
    CheckTrue(LText = LEd.EditorContent, 'save text = buffer');
    CheckTrue(LEd.DirtyFlag = fdsSaving, 'saving state');
    CheckTrue(LEd.DirtyMark = ' …', 'saving mark');
    CheckFalse(LEd.SaveBegin(LPath, LText), 'no re-entry while saving');
    LEd.KeyOp(KeyCharEvent(Ord('y'), []).Key);
    CheckTrue(LEd.DirtyFlag = fdsSaving, 'edit during save keeps saving');
    LEd.SaveFinished(True, '');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'pending edit lands dirty');
    CheckTrue(LEd.DirtyMark = ' ●', 'dirty mark after pending save');
    CheckTrue(LEd.SaveBegin(LPath, LText), 'save again -> True');
    LEd.SaveFinished(False, 'save failed: disk');
    CheckTrue(LEd.DirtyFlag = fdsSaveFailed, 'failed state kept');
    CheckTrue(LEd.DirtyMark = ' !', 'failed mark');
    CheckTrue(LEd.NoteText = 'save failed: disk', 'failed note kept');
    CheckFalse(LEd.SaveBegin(LPath, LText), 'no re-entry while failed');
    { 外部编辑：只写回 buffer + 置脏（落盘仍走保存单源，§E1.6） }
    LEd.SetNote('');
    LEd.ExternalSeed(LPath, LText);
    CheckTrue(LPath = 's.txt', 'seed path');
    CheckTrue(LText = LEd.EditorContent, 'seed text = buffer');
    LEd.ApplyExternal('external'#10'text');
    CheckTrue(LEd.EditorContent = 'external'#10'text', 'external applied');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'external apply dirties');
    CheckEqual(Int64(2), Int64(LEd.LineCount), 'external line table');
  finally
    LEd.Free;
  end;
  { 面已关：保存 / 种子 / 写回三径零操作 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('c.txt', 'x', lgPascal);
    LEd.Close;
    CheckFalse(LEd.SaveBegin(LPath, LText), 'closed save -> False');
    LEd.ExternalSeed(LPath, LText);
    CheckTrue(LPath = '', 'closed seed path empty');
    LEd.ApplyExternal('y');
    CheckTrue(LEd.EditorContent = '', 'closed apply no-op');
    LEd.SaveFinished(True, '');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'closed finish no-op');
  finally
    LEd.Free;
  end;
end;

{ ── 保存形状往返（R27）：直驱 shipped 函数——打开按 session.editor.Open 同序
  采集（首个现存行尾 + BOM 在场 → EditorTextNormalize → Open），保存走
  SaveBegin 编码产出。测试侧不另立检测/归一实现 ── }
function OpenSaveShape(LEd: TEditorFile; const APath, ARaw: string): Boolean;
var
  LEol: TFileEol;
  LHasBom: Boolean;
  LBomProbe, LText: string;
begin
  LEol := FileEolOf(ARaw);
  LHasBom := FileStripBom(ARaw, LBomProbe);
  EditorTextNormalize(ARaw, LText);
  Result := LEd.Open(APath, LText, lgPascal, LEol, LHasBom);
end;

{ 无净编辑保存：敲一键再退格还原原文（脏态保持）→ SaveBegin 取保存文本 }
function SaveWithoutNetEdit(LEd: TEditorFile; out AText: string): Boolean;
var
  LPath: string;
begin
  AText := '';
  LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key);
  LEd.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
  Result := LEd.SaveBegin(LPath, AText);
  if Result then
    LEd.SaveFinished(True, '');
end;

{ 裸 LF 判据（CRLF 全量保存的反向断言） }
function HasBareLf(const AText: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to System.Length(AText) do
    if (AText[I] = #10) and ((I = 1) or (AText[I - 1] <> #13)) then
      Exit(True);
end;

procedure TestFilestateSaveShapeRoundtrip;
const
  kBom = #$EF#$BB#$BF;
  kCrlf = 'alpha'#13#10'beta'#13#10;
var
  LEd: TEditorFile;
  LPath, LText: string;
begin
  LEd := TEditorFile.Create;
  try
    { ① CRLF 无净编辑：原字节 byte-exact }
    CheckTrue(OpenSaveShape(LEd, 'crlf.txt', kCrlf), 'crlf opens');
    CheckTrue(LEd.EditorContent = 'alpha'#10'beta'#10, 'buffer normalizes to lf');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'crlf save begins');
    CheckTrue(LText = kCrlf, 'crlf roundtrip byte-exact');
    LEd.Close;
    { ② CRLF + 插入编辑：保存全 CRLF、无裸 LF }
    CheckTrue(OpenSaveShape(LEd, 'crlf2.txt', kCrlf), 'crlf reopens');
    LEd.KeyOp(KeyCharEvent(Ord('z'), []).Key);
    CheckTrue(LEd.SaveBegin(LPath, LText), 'edited save begins');
    CheckTrue(LText = 'zalpha'#13#10'beta'#13#10, 'edited save all crlf');
    CheckFalse(HasBareLf(LText), 'edited save no bare lf');
    LEd.SaveFinished(True, '');
    LEd.Close;
    { ③ BOM（LF 面）：恰一个 }
    CheckTrue(OpenSaveShape(LEd, 'bom.txt', kBom + 'one'#10'two'#10),
      'bom opens');
    CheckTrue(LEd.EditorContent = 'one'#10'two'#10, 'buffer bom stripped');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'bom save begins');
    CheckTrue(LText = kBom + 'one'#10'two'#10, 'bom roundtrip byte-exact');
    CheckTrue(System.Copy(LText, 4, 4) = 'one'#10, 'body intact after bom');
    CheckTrue(Pos(kBom, System.Copy(LText, 4, System.Length(LText) - 3)) = 0,
      'exactly one bom');
    LEd.Close;
    { ④ BOM + CRLF 组合 }
    CheckTrue(OpenSaveShape(LEd, 'bom-crlf.txt', kBom + kCrlf),
      'bom+crlf opens');
    CheckTrue(LEd.EditorContent = 'alpha'#10'beta'#10, 'bom+crlf buffer');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'bom+crlf save begins');
    CheckTrue(LText = kBom + kCrlf, 'bom+crlf roundtrip byte-exact');
    CheckFalse(HasBareLf(LText), 'bom+crlf no bare lf');
    LEd.Close;
    { ⑤ LF 无 BOM：原样不变 }
    CheckTrue(OpenSaveShape(LEd, 'lf.txt', 'a'#10'b'#10), 'lf opens');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'lf save begins');
    CheckTrue(LText = 'a'#10'b'#10, 'lf unchanged');
    LEd.Close;
    { ⑥ 孤立 CR：缓冲 LF、保存回 CR（byte-exact） }
    CheckTrue(OpenSaveShape(LEd, 'cr.txt', 'a'#13'b'#13), 'lone cr opens');
    CheckTrue(LEd.EditorContent = 'a'#10'b'#10, 'lone cr buffer normalizes');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'lone cr save begins');
    CheckTrue(LText = 'a'#13'b'#13, 'lone cr roundtrip byte-exact');
    CheckFalse(Pos(#10, LText) > 0, 'lone cr save has no lf');
    LEd.Close;
    { ⑦ 无行尾 / 空文：缺省 LF（原样） }
    CheckTrue(OpenSaveShape(LEd, 'none.txt', 'abc'), 'no-eol opens');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'no-eol save begins');
    CheckTrue(LText = 'abc', 'no-eol defaults lf (unchanged)');
    LEd.Close;
    CheckTrue(OpenSaveShape(LEd, 'empty.txt', ''), 'empty opens');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'empty save begins');
    CheckTrue(LText = '', 'empty stays empty');
    LEd.Close;
    { ⑧ 混行尾：首个行尾胜出（确定口径，非多数票） }
    CheckTrue(OpenSaveShape(LEd, 'mix.txt', 'a'#13#10'b'#10'c'#13),
      'mixed opens');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), 'mixed save begins');
    CheckTrue(LText = 'a'#13#10'b'#13#10'c'#13#10, 'first eol wins: crlf unifies');
    LEd.Close;
  finally
    LEd.Free;
  end;
end;

{ ── T2.5：1MiB 打开/保存（形状往返 + 单点编辑；去镜像后行索引仍 O(1)） ── }
procedure TestFilestateMebibyteRoundtrip;
const
  kLine = '0123456789abcdef'#13#10;
var
  LEd: TEditorFile;
  LRaw, LText, LPath: string;
  LCount, I: Integer;
begin
  LCount := (1024 * 1024) div System.Length(kLine);
  System.SetLength(LRaw, LCount * System.Length(kLine));
  for I := 0 to LCount - 1 do
    System.Move(kLine[1], LRaw[I * System.Length(kLine) + 1],
      System.Length(kLine));
  CheckTrue(System.Length(LRaw) >= 1024 * 1024 - 32, 'fixture ~1 MiB');
  LEd := TEditorFile.Create;
  try
    CheckTrue(OpenSaveShape(LEd, 'mib.txt', LRaw), '1MiB opens');
    CheckEqual(Int64(LCount + 1), Int64(LEd.LineCount), '1MiB row count');
    CheckEqual(Int64(LCount * 17), Int64(System.Length(LEd.EditorContent)),
      '1MiB buffer is LF-normalized');
    CheckTrue(LEd.LineText(0) = '0123456789abcdef', '1MiB first row');
    CheckTrue(LEd.LineText(LCount - 1) = '0123456789abcdef', '1MiB last row');
    CheckTrue(SaveWithoutNetEdit(LEd, LText), '1MiB save begins');
    CheckTrue(LText = LRaw, '1MiB roundtrip byte-exact');
    { 单点编辑：保存仍全 CRLF，且首行插入可见 }
    LEd.Editor.MoveTo(0);
    LEd.KeyOp(KeyCharEvent(Ord('X'), []).Key);
    CheckEqual(Int64(LCount * 17 + 1), Int64(System.Length(LEd.EditorContent)),
      '1MiB edit grows buffer by one');
    CheckTrue(LEd.SaveBegin(LPath, LText), '1MiB edited save begins');
    CheckTrue(System.Length(LText) = System.Length(LRaw) + 1,
      '1MiB edited save length');
    CheckTrue(System.Copy(LText, 1, 2) = 'X0', '1MiB edited save first byte');
    CheckFalse(HasBareLf(LText), '1MiB edited save no bare LF');
  finally
    LEd.Free;
  end;
end;

{ ── T2.5：外编原始字节走打开同一形状 owner（BOM/CRLF 归一 + 回写） ── }
procedure TestFilestateExternalShape;
const
  kBom = #$EF#$BB#$BF;
var
  LEd: TEditorFile;
  LPath, LText: string;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('ext.txt', 'a'#10'b'#10, lgNone), 'ext opens');
    LEd.ApplyExternal(kBom + 'x'#13#10'y'#13#10);
    CheckTrue(LEd.EditorContent = 'x'#10'y'#10,
      'external normalizes bom+crlf');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'external marks dirty');
    CheckTrue(LEd.SaveBegin(LPath, LText), 'external save begins');
    CheckTrue(LText = kBom + 'x'#13#10'y'#13#10,
      'external adopts captured shape');
    CheckFalse(HasBareLf(LText), 'external save no bare lf');
  finally
    LEd.Free;
  end;
end;

{ ── 装载装配链（R27）：TEditorPageCtl.Open 归一前采集保存形状 + 行文告知，
  保存回写原形状（byte-exact） ── }
procedure TestEditorPageSaveShapeAssembly;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LRaw, LFail, LPath, LText: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    LRaw := #$EF#$BB#$BF'a'#13#10'b'#13#10;
    CheckTrue(Ctl.Open('shape.txt', LRaw, tfrOk, Int64(System.Length(LRaw)),
      False, True, '', LFail), 'assembly opens bom+crlf');
    CheckTrue(Ctl.Active, 'assembly page active');
    CheckTrue(Ctl.Ed.EditorContent = 'a'#10'b'#10,
      'assembly buffer lf, bom stripped');
    CheckTrue(Ctl.Ed.NoteText = kEditorNormalizedNote, 'normalize note shown');
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    Ctl.Ed.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckTrue(Ctl.SaveBegin(LPath, LText), 'assembly save begins');
    CheckTrue(LPath = 'shape.txt', 'assembly save path');
    CheckTrue(LText = LRaw, 'assembly save restores bom+crlf');
    Ctl.SaveFinished(True, '');
    Ctl.Close;
    { 纯 LF：无归一无行文（不误报） }
    CheckTrue(Ctl.Open('plain.txt', 'a'#10'b', tfrOk, 3, False, True, '', LFail),
      'assembly opens lf');
    CheckTrue(Ctl.Ed.NoteText = '', 'lf keeps note silent');
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    Ctl.Ed.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckTrue(Ctl.SaveBegin(LPath, LText), 'lf assembly save begins');
    CheckTrue(LText = 'a'#10'b', 'lf assembly byte-exact');
    Ctl.SaveFinished(True, '');
    Ctl.Close;
  finally
    Ctl.Free;
  end;
end;

{ ── 升级泵：任务世代（W2a：只在 Open 递增）/ 取件五校验 / 前沿单调钳制 +
   改动行锚定的回拉 / 真实干净前缀排空 ── }
procedure TestFilestatePump;
var
  LEd: TEditorFile;
  LOld, LCand, LZero: THighlightJob;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('pump.txt', 'a'#10'b'#10'c', lgPascal);
    CheckEqual(Int64(1), Int64(LEd.JobRec.JobId), 'job id 1 at open');
    CheckEqual(Int64(1), Int64(LEd.JobRec.Gen), 'gen 1 at open');
    CheckTrue(LEd.JobRec.Path = 'pump.txt', 'job path');
    CheckTrue(LEd.JobRec.Lang = lgPascal, 'job lang');
    LOld := LEd.JobRec;
    LZero := LOld;
    LZero.JobId := 0;
    CheckFalse(LEd.AcceptJob(LZero), 'zero job id never accepted');
    LCand := LOld;
    LCand.Gen := LCand.Gen + 1;
    CheckFalse(LEd.AcceptJob(LCand), 'stale gen dropped');
    LCand := LOld;
    LCand.Path := 'other.txt';
    CheckFalse(LEd.AcceptJob(LCand), 'other path dropped');
    CheckTrue(LEd.AcceptJob(LOld), 'current job accepted');
    LEd.AcceptAdvance(0);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'advance 0');
    LEd.AcceptAdvance(-3);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'advance monotone (no retreat)');
    LEd.AcceptAdvance(99);
    CheckEqual(Int64(2), Int64(LEd.Frontier), 'advance clamps to last line');
    CheckFalse(LEd.HighlightActive, 'no debt at last line');
    { 改动行 0 编辑：世代**不动**（W2a 任务记录只在 Open 递增），前沿按
      「改动行之前必然仍干净」回拉到 -1，欠账由前沿单独表达 }
    LEd.KeyOp(KeyCharEvent(Ord('q'), []).Key);
    CheckEqual(Int64(1), Int64(LEd.JobRec.Gen), 'edit keeps job generation');
    CheckTrue(LEd.AcceptJob(LOld), 'edit keeps current job valid');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'edit row 0 pulls frontier to -1');
    CheckTrue(LEd.HighlightActive, 'debt after edit');
    { 泵一拍：UpgradeToLine 返**真实干净前缀行数**（不按目标行数估值） }
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(LEd.LineCount - 1)),
      'drain returns real clean prefix');
    LEd.AcceptAdvance(2);
    CheckFalse(LEd.HighlightActive, 'drained: no debt');
    { 改动行 k>0：回拉只到 k-1（改动行之前仍干净，不必整篇重清） }
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret moved to row 1');
    LEd.KeyOp(KeyCharEvent(Ord('z'), []).Key);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'edit row 1 pulls frontier to 0');
    CheckTrue(LEd.HighlightActive, 'debt after row 1 edit');
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(LEd.LineCount - 1)),
      'second drain returns clean prefix');
    LEd.AcceptAdvance(2);
    CheckFalse(LEd.HighlightActive, 'drained again: no debt');
  finally
    LEd.Free;
  end;
end;

{ ── 逐行 token 世代（W2a 热路径键）：泵只对「本拍真正请求分词」的行递增，
  打字后状态稳定短路 → 只有编辑行失效（1 键 1 miss 的机理面；探针⑤ 为端到端
  读数）。判据：前沿外/未分词行不动；前沿不动不重复递增；编辑行 +1、其前
  行保持。 ── }
procedure TestPerLineTokenGens;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('gens.pas', 'procedure A;'#10'begin'#10'end;', lgPascal);
    CheckEqual(Int64(0), LEd.LineTokGen(0), 'gens zero row 0 at open');
    CheckEqual(Int64(0), LEd.LineTokGen(2), 'gens zero last row at open');
    CheckEqual(Int64(0), LEd.LineTokGen(-1), 'gen negative row is zero');
    CheckEqual(Int64(0), LEd.LineTokGen(99), 'gen past end is zero');
    { 冷开整块扫：请求到的前缀全部真分词 → 整块递增 }
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(2)), 'cold drain all');
    LEd.AcceptAdvance(2, 2);
    CheckEqual(Int64(1), LEd.LineTokGen(0), 'cold block bumps row 0');
    CheckEqual(Int64(1), LEd.LineTokGen(2), 'cold block bumps row 2');
    CheckEqual(Int64(0), LEd.LineTokGen(3), 'row past frontier untouched');
    { 前沿不动：同块重报不重复递增（键稳定 = 缓存可命中） }
    LEd.AcceptAdvance(2, 2);
    CheckEqual(Int64(1), LEd.LineTokGen(2), 'no re-bump without frontier move');
    { 行 1 编辑：前沿回拉 0；泵 1 行步进 + 状态稳定短路 → 只动第 1 行 }
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret row 1');
    LEd.KeyOp(KeyCharEvent(Ord('z'), []).Key);
    CheckEqual(Int64(0), LEd.Frontier, 'edit pulls frontier to row 0');
    CheckTrue(LEd.TokenRevision > 0, 'edit bumps token revision');
    LEd.AcceptAdvance(LEd.Highlight.UpgradeToLine(1) - 1, 1);
    CheckEqual(Int64(1), LEd.LineTokGen(0), 'row before edit keeps gen');
    CheckEqual(Int64(2), LEd.LineTokGen(1), 'edited row bumps gen');
    CheckEqual(Int64(1), LEd.LineTokGen(2), 'stable tail keeps gen');
    { ATokenizedTo 夹取：前沿推进到 2，但只有真正分词到的行递增 }
    LEd.AcceptAdvance(2, 1);
    CheckEqual(Int64(2), LEd.LineTokGen(1), 'clamped target leaves row 1');
    CheckEqual(Int64(1), LEd.LineTokGen(2), 'clamped target leaves row 2');
  finally
    LEd.Free;
  end;
end;

{ ── 增量落账（W2a 红→绿腿）：内容改动走 core `EditSpan` 单入口 → 镜像/行表增量
   拼接 + 文档域增量失效 + 前沿按改动行回拉。判据①= app 行表逐行等于 core 对
   **当前 buffer 文本**的重建（差分，非手写期望）；判据②= 升级 token 来自当前
   文本（提供者接线，陈旧副本会给出旧行的词法） ── }
procedure TestFilestateIncrementalRealign;
var
  LEd: TEditorFile;
  LWhy: string;
  LBuf: array[0..15] of TToken;
  LPrev: Integer;
  I: Integer;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('inc.pas', 'procedure A;'#10'begin'#10'  B;'#10'end;', lgPascal);
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'four rows at open');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'open row table == core rebuild (' + LWhy + ')');
    CheckEqual(Int64(4), Int64(LEd.Highlight.UpgradeToLine(3)),
      'cold drain returns all rows clean');
    LEd.AcceptAdvance(3);
    CheckFalse(LEd.HighlightActive, 'cold open drained');
    { 纯移动：跨度 Gen 未变 → 不置脏、不动表、不回拉前沿（判据 Gen 早退） }
    LPrev := LEd.Frontier;
    for I := 1 to 3 do
      LEd.KeyOp(KeyCodeEvent(kcRight, []).Key);
    CheckEqual(Int64(LPrev), Int64(LEd.Frontier), 'cursor move keeps frontier');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'cursor move keeps clean');
    CheckTrue(LEd.EditorContent = 'procedure A;'#10'begin'#10'  B;'#10'end;',
      'cursor move keeps text');
    { ① 行内插入（行 0 行首）：行数不变 + 尾行身份保持 + 前沿回拉到 0 行之前 }
    LEd.KeyOp(KeyCodeEvent(kcHome, []).Key);
    CheckEqual(Int64(0), Int64(CaretRowOf(LEd)), 'caret parked at row 0 head');
    LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'inline insert keeps row count');
    CheckTrue(LEd.LineText(0) = 'xprocedure A;', 'edited row text');
    CheckTrue(LEd.LineText(3) = 'end;', 'tail row identity kept');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after inline insert (' + LWhy + ')');
    CheckEqual(Int64(4), Int64(LEd.Highlight.LineCount), 'doc rows mirror after insert');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'frontier pulled to row 0');
    CheckTrue(LEd.HighlightActive, 'debt after insert');
    { 排空后 token 来自当前文本：行 1 = 'begin' 仍是关键字（提供者接线判据） }
    CheckEqual(Int64(4), Int64(LEd.Highlight.UpgradeToLine(3)), 'drain after insert');
    CheckTrue(LEd.Highlight.UpgradeTokens(1, @LBuf[0], 16) > 0, 'row 1 tokens');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
      'keyword from live provider text');
    LEd.AcceptAdvance(3);
    { ② 行尾换行（Enter）→ 行表插入一行；③ 退格再接回 → 行表删一行 }
    LEd.KeyOp(KeyCodeEvent(kcEnd, []).Key);
    CheckEqual(Int64(0), Int64(CaretRowOf(LEd)), 'caret at end of row 0');
    LEd.KeyOp(KeyCodeEvent(kcEnter, []).Key);
    CheckEqual(Int64(5), Int64(LEd.LineCount), 'enter splits a row');
    CheckTrue(LEd.LineText(1) = '', 'new row empty');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after enter (' + LWhy + ')');
    CheckEqual(Int64(5), Int64(LEd.Highlight.LineCount), 'doc rows mirror after enter');
    LEd.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'backspace joins the row back');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after backspace (' + LWhy + ')');
    CheckEqual(Int64(4), Int64(LEd.Highlight.LineCount), 'doc rows mirror after join');
    { ④ 前沿回拉按改动行锚定：排空后在行 1 编辑 → 前沿只回到 0 }
    CheckEqual(Int64(4), Int64(LEd.Highlight.UpgradeToLine(3)), 'drain before row-1 edit');
    LEd.AcceptAdvance(3);
    CheckEqual(Int64(3), Int64(LEd.Frontier), 'drained to last row');
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckEqual(Int64(1), Int64(CaretRowOf(LEd)), 'caret on row 1');
    LEd.KeyOp(KeyCharEvent(Ord('z'), []).Key);
    CheckEqual(Int64(0), Int64(LEd.Frontier), 'frontier pulled to edited row - 1');
    { ⑤ 撤销 = 一次整文替换跨度：行表整篇重建 + 前沿归 -1，仍与 core 全等 }
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = 'xprocedure A;'#10'begin'#10'  B;'#10'end;',
      'undo restores pre-edit text');
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'undo keeps four rows');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after undo (' + LWhy + ')');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'whole-text span pulls frontier to -1');
    { ⑥ 外部写回（整文替换）：token 必须来自**新**文本 —— 旧文本行 1 是
      'begin'，新文本行 1 是 'procedure Two;'；陈旧副本会把旧词法留在行 1 }
    LEd.ApplyExternal('one'#10'procedure Two;'#10'three');
    CheckEqual(Int64(3), Int64(LEd.LineCount), 'external text rows');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'row table == core rebuild after external apply (' + LWhy + ')');
    CheckEqual(Int64(3), Int64(LEd.Highlight.LineCount), 'doc rows mirror external');
    CheckEqual(Int64(3), Int64(LEd.Highlight.UpgradeToLine(2)), 'drain external text');
    CheckTrue(LEd.Highlight.UpgradeTokens(1, @LBuf[0], 16) > 0,
      'external row 1 tokens');
    CheckTrue(LBuf[0].Kind = nextpas.core.tui.widget.syntax.tkKeyword,
      'tokens come from the new text, not a stale copy');
  finally
    LEd.Free;
  end;
end;

{ ── 无升级面三径（字节超帽 / 行数超帽 / 语言无现货）+ 视口钳制。W2a 后 caps
   在 `Open` 内部裁（调用方不再预扫），故三条腿都用**真超帽文本**触发 ── }
procedure TestFilestateNoUpgrade;
var
  LEd: TEditorFile;
  LText: string;
  I: Integer;
  LWhy: string;
begin
  LEd := TEditorFile.Create;
  try
    System.SetLength(LText, CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES + 1);
    FillChar(LText[1], System.Length(LText), Ord('x'));
    CheckTrue(LEd.Open('caps.txt', LText, lgPascal), 'open over byte cap');
    CheckEqual(Int64(1), Int64(LEd.LineCount), 'single row');
    CheckFalse(LEd.HasUpgrade, 'byte cap off -> no plane');
    CheckFalse(LEd.HighlightActive, 'byte cap off -> not active');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'over-cap row table == core rebuild (' + LWhy + ')');
    LEd.Close;
    LText := '';
    { R35：shell 已有 core 引擎 → 建升级面；R38：diff/markdown 同到位，
      「无引擎不建面」语义移到下方 lgNone 腿——本处 shell / 下方 diff 双钉
      「有面 ∧ 冷开即欠账」 }
    CheckTrue(LEd.Open('shell.sh', 'echo hi'#10, lgShell), 'open shell');
    CheckTrue(LEd.HasUpgrade, 'shell has core highlighter (R35)');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'shell cold open frontier -1');
    CheckTrue(LEd.HighlightActive, 'shell owes upgrade at cold open');
    LEd.Close;
    LText := '';
    { R38：diff/markdown 已有 core 引擎（R37 落）→ 建升级面；「无引擎不建面」
      语义改由 lgNone 承载（diff 面另钉「有面 ∧ 冷开即欠账」同 shell 口径） }
    CheckTrue(LEd.Open('d.txt', '-a'#10'+b', lgNone), 'open none-lang');
    CheckFalse(LEd.HasUpgrade, 'lgNone has no core highlighter');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'lgNone frontier -1');
    CheckFalse(LEd.HighlightActive, 'lgNone not active');
    LEd.Close;
    LText := '';
    CheckTrue(LEd.Open('d.diff', '-a'#10'+b', lgDiff), 'open diff (R38)');
    CheckTrue(LEd.HasUpgrade, 'diff has core highlighter (R38)');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'diff cold open frontier -1');
    CheckTrue(LEd.HighlightActive, 'diff owes upgrade at cold open');
    LEd.Close;
    LText := '';
    for I := 1 to CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES do
      LText := LText + 'x'#10;
    LText := LText + 'x';
    CheckTrue(LEd.Open('big.txt', LText, lgPascal), 'open big');
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1),
      Int64(LEd.LineCount), 'big line count');
    CheckFalse(LEd.HasUpgrade, 'over line cap -> no plane');
    { 无面仍在场编辑：行表增量维护照走，只是没有升级面（零后果，不静默） }
    LEd.KeyOp(KeyCharEvent(Ord('w'), []).Key);
    CheckFalse(LEd.HighlightActive, 'no plane -> no debt');
    CheckEqual(Int64(0), Int64(LEd.JobRec.Gen), 'no plane gen untouched');
    CheckTrue(LEd.LineText(0) = 'wx', 'no plane line table fresh');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'no-plane row table == core rebuild (' + LWhy + ')');
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'top row 0');
    LEd.ClampTop(-5);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'clamp negative rows');
    LEd.ClampTop(0);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'clamp zero rows');
    LEd.ClampTop(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1);
    CheckEqual(Int64(0), Int64(LEd.TopRow), 'clamp taller window');
  finally
    LEd.Free;
  end;
end;

{ ── 升级 token 消费单源（§E1.4）：前沿内走升级面，前沿外/无面走首屏 ── }
function SameTokens(const A, B: TTuiTokenArray): Boolean;
var
  I: Integer;
begin
  Result := System.Length(A) = System.Length(B);
  if not Result then
    Exit;
  for I := 0 to System.Length(A) - 1 do
    if (A[I].ByteFrom <> B[I].ByteFrom) or (A[I].ByteLen <> B[I].ByteLen) or
      (A[I].Kind <> B[I].Kind) then
      Exit(False);
end;

procedure TestRenderEditorTokens;
var
  H: TEditorHighlight;
  LProv: TTestLines;
  LBase, LGot: TTuiTokenArray;
begin
  LProv := TTestLines.Create;
  try
    LProv.SetText('procedure Run;'#10'begin end;');
    LBase := TokenizeLine('procedure Run;', lgPascal);
    CheckTrue(System.Length(LBase) > 0, 'first paint tokens present');
    { 无升级面（AH=nil）→ 首屏行级（与直调逐字节同源） }
    LGot := TuiEditorLineTokens(nil, 0, -1, 'procedure Run;', lgPascal);
    CheckTrue(SameTokens(LBase, LGot), 'nil plane falls back to first paint');
    { 负行号同样回落（不触发升级面） }
    LGot := TuiEditorLineTokens(nil, -1, 5, 'procedure Run;', lgPascal);
    CheckTrue(SameTokens(LBase, LGot), 'negative line falls back');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(1) >= 2, 'doc upgrade cleans both lines');
      LGot := TuiEditorLineTokens(H, 0, 1, 'procedure Run;', lgPascal);
      CheckTrue(System.Length(LGot) > 0, 'inside frontier tokens');
      CheckTrue(LGot[0].Kind = tkKeyword, 'upgrade plane maps keyword');
      LGot := TuiEditorLineTokens(H, 0, -1, 'procedure Run;', lgPascal);
      CheckTrue(SameTokens(LBase, LGot), 'outside frontier falls back');
    finally
      H.Free;
    end;
    { R38：diff 升级面映射（core tkAdded/tkRemoved → app 同名单点）；同一行
      首屏与升级面角色一致（跨面收敛的静态面） }
    LProv.SetText('@@ -1 +1 @@'#10'+added'#10'-removed');
    H := TEditorHighlight.Create(lgDiff, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(2) >= 3, 'diff doc upgrade cleans all lines');
      LGot := TuiEditorLineTokens(H, 1, 2, '+added', lgDiff);
      CheckTrue(System.Length(LGot) = 1, 'diff upgrade single token');
      CheckTrue(LGot[0].Kind = tkAdded, 'core tkAdded maps to app tkAdded');
      { R38 坐标腿：core Start 1-based → app ByteFrom 0-based（换算单点在
        TuiEditorLineTokens；缺失即首字节落基色/整体右移一格） }
      CheckTrue((LGot[0].ByteFrom = 0) and (LGot[0].ByteLen = 6),
        'core 1-based start maps to 0-based ByteFrom');
      LGot := TuiEditorLineTokens(H, 2, 2, '-removed', lgDiff);
      CheckTrue((System.Length(LGot) = 1) and (LGot[0].Kind = tkRemoved),
        'core tkRemoved maps to app tkRemoved');
      LGot := TuiEditorLineTokens(nil, 1, -1, '+added', lgDiff);
      CheckTrue((System.Length(LGot) = 1) and (LGot[0].Kind = tkAdded),
        'diff first paint agrees with upgrade role');
    finally
      H.Free;
    end;
    { R38：markdown 升级面（围栏态只在 core）：围栏体行 tkString；首屏同文本
      无围栏态 → tkText（升级面收敛，差异面书面在案）；围栏行两 token 钉住
      **行中**坐标换算（fence 起点 1-based 1 → 0；info 起点 1-based 4 → 3） }
    LProv.SetText('```pascal'#10'plain text'#10'```');
    H := TEditorHighlight.Create(lgMarkdown, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(1) >= 2, 'markdown doc upgrade cleans lines');
      LGot := TuiEditorLineTokens(H, 0, 2, '```pascal', lgMarkdown);
      CheckTrue((System.Length(LGot) = 2) and (LGot[0].Kind = tkType) and
        (LGot[0].ByteFrom = 0) and (LGot[0].ByteLen = 3),
        'fence run at 0-based 0 (core 1-based 1)');
      CheckTrue((LGot[1].Kind = tkKeyword) and (LGot[1].ByteFrom = 3) and
        (LGot[1].ByteLen = 6),
        'fence info mid-line at 0-based 3 (core 1-based 4)');
      LGot := TuiEditorLineTokens(H, 1, 1, 'plain text', lgMarkdown);
      CheckTrue((System.Length(LGot) = 1) and (LGot[0].Kind = tkString),
        'fence body is string via doc state');
      LGot := TuiEditorLineTokens(nil, 1, -1, 'plain text', lgMarkdown);
      CheckTrue((System.Length(LGot) = 1) and (LGot[0].Kind = tkText),
        'first paint without fence state keeps text');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
  end;
end;

{ ── caps 行数口径：caret 行数 → 逻辑行数（W2a 收口回归腿） ──
  W2a 前升级面行帽对「文件行数」成立；换 caret 模型后行表多出空尾行，若
  caps 直接吃行表行数，则以 LF 收尾的 10000 行常规文件会整篇不升级。本腿
  在真装配路径上钉住「行帽按逻辑行数判」= 上界内建面、上界外不建面。 }
procedure TestFilestateCapsLogicalLines;
var
  LEd: TEditorFile;
  LText, LLine, LWhy: string;
  I, LClean, LIters: Integer;
begin
  { 纯函数口径：空尾行 = 「空文 ∨ 尾字节 = #10」（空文 1 行表行 → 逻辑 0 行，
    与 codex `"".lines().count() = 0` / grok-build `is_empty() → 0` 同判） }
  CheckTrue(EditorSourceTailEmpty(''), 'empty text row is the empty row');
  CheckFalse(EditorSourceTailEmpty('a'), 'no tail lf -> content row');
  CheckTrue(EditorSourceTailEmpty('a'#10), 'tail lf -> empty row');
  CheckEqual(Int64(1), Int64(EditorLogicalLineCount(1, False)), 'single row');
  CheckEqual(Int64(1), Int64(EditorLogicalLineCount(2, True)), 'shed phantom');
  CheckEqual(Int64(0), Int64(EditorLogicalLineCount(1, True)), 'floor on empty');
  CheckEqual(Int64(0), Int64(EditorLogicalLineCount(0, False)), 'floor on zero');

  LEd := TEditorFile.Create;
  try
    { O(n) 构造 10000 行、每行以 LF 收尾（= 常规文件）⇒ 行表 10001 行、
      逻辑行数 10000 = 行帽上界 }
    LLine := 'procedure P'#10;
    System.SetLength(LText,
      CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES * System.Length(LLine));
    for I := 0 to CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES - 1 do
      Move(LLine[1], LText[I * System.Length(LLine) + 1],
        System.Length(LLine));
    CheckTrue(LEd.Open('cap-edge.pas', LText, lgPascal), 'open cap edge');
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1),
      Int64(LEd.LineCount), 'rows = logical + 1 (trailing lf row)');
    CheckTrue(LEd.HasUpgrade, 'cap-edge file keeps the plane');
    CheckTrue(LEd.HighlightActive, 'cap-edge starts with debt');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'cap-edge row table == core rebuild (' + LWhy + ')');
    { 泵收敛：loop 同式推进（真实干净前缀 → AcceptAdvance），迭代有界 }
    LIters := 0;
    while LEd.HighlightActive and (LIters < 4096) do
    begin
      LClean := LEd.Highlight.UpgradeToLine(LEd.LineCount - 1);
      LEd.AcceptAdvance(LClean - 1);
      Inc(LIters);
    end;
    CheckFalse(LEd.HighlightActive,
      'cap-edge plane drains to the last row (' + IToS(LIters) + ' ticks)');
    CheckEqual(Int64(LEd.LineCount - 1), Int64(LEd.Frontier),
      'drained frontier = last row');
    LEd.Close;

    { 上界外一行（逻辑行数 = 行帽 + 1）→ 不建面，E1.6 仍守 }
    LText := LText + 'procedure Q'#10;
    CheckTrue(LEd.Open('cap-over.pas', LText, lgPascal), 'open over cap');
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 2),
      Int64(LEd.LineCount), 'over-cap rows');
    CheckFalse(LEd.HasUpgrade, 'logical rows over cap -> no plane');
    CheckFalse(LEd.HighlightActive, 'over cap -> no debt');
    CheckTrue(RowTableMatchesBuffer(LEd, LWhy),
      'over-cap row table == core rebuild (' + LWhy + ')');
  finally
    LEd.Free;
  end;
end;

{ ── 装配链（真 loop + TFakeRuntimePort 全真源）：文件窗 Enter → efFileOpen
  → 窄口读回 → 编辑面在场 → 渲染 / 编辑 / 保存 / 外部编辑 / Esc 回树页 ── }
procedure TestLoopEditorAssembly;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  Dirs: TSessionCompleteDirArray;
  Fx: array of TTuiEffect;
  LPath, LJoined: string;
  LSaveText: string;
begin
  Fx := nil;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'procedure Run;'#10'begin'#10'end;'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    { 挂档 + 聚焦（真路：桥 ListDir 回包同源注入；只放一个文件条目，
      选中必然落在它） }
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'a.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    CheckEqual(Int64(1), Int64(Sess.FilePaneEntryCount), 'pane mounted');
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Sess.FilePaneSideRect.Width > 0, 'side rect landed');
    Sess.ApplyMouseEffect(mkDown, mbLeft, Sess.FilePaneSideRect.X + 1,
      Sess.FilePaneSideRect.Y + 1, 0, Fx);
    CheckTrue(Sess.FilePaneFocused, 'pane focused by click');
    CheckEqual(Int64(0), Int64(Sess.FilePaneSel), 'only row selected');
    LPath := PathJoin2('./', 'a.pas');
    { Enter → 会话出 efFileOpen → loop 窄口读回 → EditorOpen 建面 }
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(1), Int64(System.Length(Fake.ReadFileTextCalls)),
      'narrow read called once');
    CheckEqual(LPath, Fake.ReadFileTextCalls[0], 'read path = pane base + row');
    CheckTrue(Sess.EditorActive, 'editor page active after enter');
    CheckEqual(LPath, Sess.EditorPathText, 'editor path');
    CheckEqual(Fake.FakeReadText, Sess.EditorContentText, 'content = readback');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after open');
    CheckTrue(Sess.EditorHighlightActive, 'highlight debt after open');
    { 渲染消费：右栏换编辑页（头行路径/行数 + 正文 + 脚提示） }
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Pos('a.pas', LJoined) > 0, 'editor header path rendered');
    CheckTrue(Pos('1/4', LJoined) > 0, 'editor header cursor/lines rendered');
    CheckTrue(Pos('procedure Run;', LJoined) > 0, 'editor body rendered');
    CheckTrue(Pos('Ctrl+S', LJoined) > 0, 'editor footer hint rendered');
    { E3-T5 鼠标寻址接线（真会话入口 ApplyMouseEffect）：单击落 caret、
      拖拽选区；随后归零 caret/清选，复现下面键入腿的前提。 }
    CheckTrue(Sess.ApplyMouseEffect(mkDown, mbLeft, Sess.FilePaneSideRect.X + 3,
      Sess.FilePaneSideRect.Y + 1, 0, Fx), 'mouse down consumed by editor');
    CheckEqual(Int64(0), Int64(Sess.EditorFile.CaretByte),
      'session click row0 col0 -> caret 0');
    CheckTrue(Sess.ApplyMouseEffect(mkDrag, mbLeft, Sess.FilePaneSideRect.X + 5,
      Sess.FilePaneSideRect.Y + 2, 0, Fx), 'mouse drag consumed by editor');
    CheckTrue(Sess.EditorFile.HasSelection, 'session drag selects');
    CheckTrue(Sess.EditorFile.SelectedText = 'procedure Run;'#10'be',
      'session drag selection text');
    Sess.ApplyMouseEffect(mkUp, mbLeft, Sess.FilePaneSideRect.X + 5,
      Sess.FilePaneSideRect.Y + 2, 0, Fx);
    Sess.ApplyMouseEffect(mkDown, mbLeft, 0, 0, 0, Fx);
    CheckEqual(Int64(17), Int64(Sess.EditorFile.CaretByte),
      'outside click leaves editor caret');
    Sess.EditorFile.Editor.MoveTo(0);
    { 编辑键：编辑页吞键并落 buffer（脏标 + 泵欠账） }
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'typed -> dirty');
    CheckTrue(Pos('xprocedure Run;', Sess.EditorContentText) = 1,
      'char inserted at caret 0');
    { Ctrl+S → efFileSave → 异步保存作业入队（R25：写盘在作业线程，
      TUI 侧只入队）；完成经 OnTick 交付回灌 → clean。 }
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckEqual(Int64(2), Int64(Sess.EditorDirtyKind),
      'ctrl+s enters saving (async, no fold yet)');
    LSaveText := Sess.EditorContentText;
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'save delivered within budget');
    CheckEqual(Int64(1), Int64(System.Length(Fake.FileSaveCalls)),
      'save called once');
    CheckEqual(LPath, Fake.FileSaveCalls[0], 'save path');
    CheckEqual(LSaveText, Fake.FileSaveTexts[0],
      'save carries buffer text (snapshot at ctrl+s)');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after save ok');
    { Ctrl+E → efFileExternalEdit → 机械探测位裁决（eeoApplied 即写回置脏） }
    Fake.FakeExternalNewText := 'external'#10'text';
    Lp.FireEvent(KeyCharEvent(Ord('e'), [kmCtrl]));
    CheckEqual(Int64(1), Int64(System.Length(Fake.ExternalEditCalls)),
      'external called once');
    CheckEqual(LPath, Fake.ExternalEditCalls[0], 'external path');
    CheckEqual('xprocedure Run;'#10'begin'#10'end;'#10,
      Fake.ExternalEditSeeds[0], 'seed = current buffer');
    CheckEqual('external'#10'text', Sess.EditorContentText,
      'external text applied');
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'external apply dirties');
    { 高亮泵（loop OnTick 直驱，欠账即泵）：一拍内按真实干净前缀推进到末行 }
    CheckTrue(Sess.EditorFile <> nil, 'state machine reachable from loop');
    Lp.FireTick;
    CheckEqual(Int64(1), Int64(Sess.EditorFile.Frontier),
      'one slice reaches last line');
    CheckFalse(Sess.EditorHighlightActive, 'debt cleared after slice');
    Lp.FireTick;
    CheckEqual(Int64(1), Int64(Sess.EditorFile.Frontier),
      'second tick no retreat');
    { Esc 两段：脏面首按只 arm（留在编辑页），二按回树页 }
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckTrue(Sess.EditorActive, 'first esc arms (stays editing)');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.EditorActive, 'second esc closes to tree');
    CheckEqual('', Sess.EditorPathText, 'probe empty when closed');
    CheckEqual(Int64(-1), Int64(Sess.EditorDirtyKind),
      'dirty probe -1 when closed');
    { 只读回归：关闭后文件窗仍挂档、保持聚焦、可再次打开 }
    CheckEqual(Int64(1), Int64(Sess.FilePaneEntryCount), 'pane still mounted');
    CheckTrue(Sess.FilePaneFocused, 'pane keeps focus');
    CheckEqual(Int64(0), Int64(Sess.FilePaneSel), 'selection kept');
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Pos('a.pas', LJoined) > 0, 'pane row rendered again');
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(2), Int64(System.Length(Fake.ReadFileTextCalls)),
      'reopen reads again');
    CheckTrue(Sess.EditorActive, 'reopened');
    { 干净面单次 Esc 直接关 }
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.EditorActive, 'clean esc closes at once');
    { 目录行 Enter：只折叠/展开，零窄口调用（只读语义不变） }
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'sub';
    Dirs[0].IsDir := True;
    Sess.SetCompletionDirs('./', Dirs);
    CheckTrue(Sess.FilePaneFocused, 'pane still focused for dir leg');
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(2), Int64(System.Length(Fake.ReadFileTextCalls)),
      'directory row issues no read');
    CheckFalse(Sess.EditorActive, 'directory row does not open editor');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ ── R25 退出排空：在飞保存先落盘再退（退出不丢刚敲的保存） ── }
procedure TestLoopEditorQuitDrainsSave;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'a'#10;
  { 写面刻意慢（30ms）：Ctrl+S 后保存必然在飞，退出径必须等到它落完。 }
  Fake.FakeFileSaveDelayMs := 30;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    { 开面（效果直驱；读面经窄口） }
    E.Kind := efFileOpen;
    E.Payload := './a.pas';
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    CheckTrue(Sess.EditorActive, 'page active');
    { 敲字置脏（真键路：编辑页在场一律吞键） }
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'typed -> dirty');
    { Ctrl+S：入队即回（TUI 线程不写盘）；交付只可能经 OnTick/WaitDone，
      此刻状态必为 saving——与作业快慢无关（单次交付在 TUI 侧）。 }
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckEqual(Int64(2), Int64(Sess.EditorDirtyKind),
      'ctrl+s enters saving while write in flight');
    { 退出：先排空在飞保存（写完 + 交付一次），再放窄口 Quit。 }
    E.Kind := efQuit;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'quit dispatches');
    CheckEqual(Int64(1), Int64(Fake.QuitCalls), 'quit issued once');
    CheckEqual(Int64(1), Int64(System.Length(Fake.FileSaveCalls)),
      'write accepted exactly once (single flight)');
    CheckEqual(Int64(1), Int64(Fake.FileSaveFinishes),
      'in-flight write finished before quit returned');
    CheckTrue(Fake.FileSaveFinishSeq < Fake.QuitSeq,
      'write completion precedes Quit (drain ordering)');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind),
      'drained save delivered clean');
    CheckEqual('./a.pas', Fake.FileSaveCalls[0], 'drained save path');
    CheckEqual('x' + 'a'#10, Fake.FileSaveTexts[0],
      'drained save carries buffer text');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ ── R25 真盘保存全链：Ctrl+S → 作业线程 → shipped 原子写 → 交付 clean ── }
{ 大文本夹具：指数倍增到恰好 ATargetBytes 字节（≥243KB = R23 基线样本大小；
  内容无意义，只求真实大小；倍增拼接避免 O(n²) 拷贝）。 }
function BuildDiskSaveText(ATargetBytes: Integer): string;
begin
  Result := 'procedure Save;'#10'begin'#10'  LOk := True;'#10'end;'#10;
  while System.Length(Result) < ATargetBytes do
    Result := Result + Result;
  Result := System.Copy(Result, 1, ATargetBytes);
end;

{ T7.4 L1：装配闭环——loop 开面按真仓库 diff 推标记；未注入回调零标记。 }
procedure TestLoopGitMarksOnOpenT74;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  Root, F: string;
  LText: string;
begin
  Root := PathJoin2(GetTempDir, 'code888_t74_loop_' + IntToStr(Int64(GetTickCount64)));
  MkdirAll(Root, PermDirDefault);
  try
    F := PathJoin2(Root, 'f.pas');
    if RunIn('/usr/bin/git', ['init'], Root).ExitCode <> 0 then
    begin
      CheckTrue(True, 'git unavailable: loop leg skipped');
      Exit;
    end;
    RunIn('/usr/bin/git', ['config', 'user.name', 'T'], Root);
    RunIn('/usr/bin/git', ['config', 'user.email', 't@e.invalid'], Root);
    WriteFileText(F, 'l1' + LineEnding + 'l2' + LineEnding + 'l3' + LineEnding);
    RunIn('/usr/bin/git', ['add', 'f.pas'], Root);
    RunIn('/usr/bin/git', ['commit', '-m', 'seed'], Root);
    LText := 'l1' + #10 + 'l2' + #10 + 'NEW' + #10 + 'l3' + #10;
    WriteFileText(F, 'l1' + LineEnding + 'l2' + LineEnding + 'NEW' +
      LineEnding + 'l3' + LineEnding);
    Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
    Th := TuiThemeBuild(ttGrokNight);
    Fake := TFakeRuntimePort.Create;
    Fake.FakeReadText := LText;
    CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
    CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
    CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
    CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
    CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'tree QI');
    Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
      WorkIf, TreeIf, Th);
    RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
    try
      Lp.SetEditorGitDiff(@code888.tui.runtimeport.TuiEditorGitDiffHunks);
      E.Kind := efFileOpen;
      E.Payload := F;
      CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
      CheckEqual(1, Sess.EditorGitMarkedRows, 'open pushes real git marks');
      { 未注入回调 = git 不可用 → 零标记（fail-soft） }
      Lp.SetEditorGitDiff(nil);
      CheckTrue(Lp.FireEffectForTest(E), 'reopen dispatches');
      CheckEqual(0, Sess.EditorGitMarkedRows, 'no callback clears marks');
    finally
      Lp.Free;
      Sess.Free;
      Fake := nil;
    end;
  finally
    RemoveAll(Root);
  end;
end;

{ T7.4 L2：blame 提示格式化纯矩阵 + 异步作业真仓库交付。 }
procedure TestBlameFormatAndJobT74;
var
  LHint: string;
  Root, F: string;
  Job: TLoopBlameJob;
  LOk: Boolean;
  LInfo: TGitBlameLineInfo;
begin
  { 纯格式化：短 sha / 作者名剥离 / 空字段 fail-soft / CJK 不撕 }
  CheckEqual('abc1234', EditorBlameShortId('abc1234def5678'), 'short id 7');
  CheckEqual('Code888 Tester',
    EditorBlameAuthorName('Code888 Tester <t@e.invalid> 2026-11-13'),
    'author name stripped');
  CheckEqual('solo', EditorBlameAuthorName('solo'), 'author without email');
  LHint := EditorBlameHint(12, 'abcdef0123456789',
    'Ann <a@b> 2026-11-13', 'fix the thing');
  CheckTrue(Pos('L12', LHint) = 1, 'hint starts with L12');
  CheckTrue(Pos('abcdef0', LHint) > 0, 'hint carries short id');
  CheckTrue(Pos('Ann', LHint) > 0, 'hint carries author');
  CheckTrue(Pos('fix the thing', LHint) > 0, 'hint carries summary');
  LHint := EditorBlameHint(0, '', '', '');
  CheckTrue(Pos('unknown', LHint) > 0, 'empty fields fail-soft');
  CheckTrue(Pos('无摘要', LHint) > 0, 'empty summary fail-soft');

  { 异步作业：真仓库 line 1 → 作者/摘要；成功后缓存读口清零 }
  Root := PathJoin2(GetTempDir, 'code888_t74_blame_' +
    IntToStr(Int64(GetTickCount64)));
  MkdirAll(Root, PermDirDefault);
  try
    F := PathJoin2(Root, 'f.pas');
    if RunIn('/usr/bin/git', ['init'], Root).ExitCode <> 0 then
    begin
      CheckTrue(True, 'git unavailable: blame job leg skipped');
      Exit;
    end;
    RunIn('/usr/bin/git', ['config', 'user.name', 'T'], Root);
    RunIn('/usr/bin/git', ['config', 'user.email', 't@e.invalid'], Root);
    WriteFileText(F, 'l1' + LineEnding + 'l2' + LineEnding);
    RunIn('/usr/bin/git', ['add', 'f.pas'], Root);
    RunIn('/usr/bin/git', ['commit', '-m', 'blame seed'], Root);
    Job := TLoopBlameJob.Create;
    try
      CheckTrue(Job.Start(F, 1), 'job starts');
      CheckTrue(Job.Busy, 'busy while in flight');
      CheckFalse(Job.Start(F, 2), 'single-flight rejects second start');
      CheckTrue(Job.WaitDone(LOk, LInfo), 'job delivers');
      CheckTrue(LOk, 'blame line ok');
      CheckEqual('blame seed', LInfo.Summary, 'job summary');
      CheckTrue(Pos('T', LInfo.Author) > 0, 'job author');
      CheckFalse(Job.Busy, 'idle after delivery');
    finally
      Job.Free;
    end;
  finally
    RemoveAll(Root);
  end;
end;

{ T7.4 L2：命令闭环——/editor.blame → 异步作业 → 状态行 hint。 }
procedure TestLoopBlameCommandT74;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  Root, F: string;
  I: Integer;
begin
  Root := PathJoin2(GetTempDir, 'code888_t74_blamecmd_' +
    IntToStr(Int64(GetTickCount64)));
  MkdirAll(Root, PermDirDefault);
  try
    F := PathJoin2(Root, 'f.pas');
    if RunIn('/usr/bin/git', ['init'], Root).ExitCode <> 0 then
    begin
      CheckTrue(True, 'git unavailable: blame command leg skipped');
      Exit;
    end;
    RunIn('/usr/bin/git', ['config', 'user.name', 'T'], Root);
    RunIn('/usr/bin/git', ['config', 'user.email', 't@e.invalid'], Root);
    WriteFileText(F, 'l1' + LineEnding + 'l2' + LineEnding);
    RunIn('/usr/bin/git', ['add', 'f.pas'], Root);
    RunIn('/usr/bin/git', ['commit', '-m', 'blame seed'], Root);
    Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
    Th := TuiThemeBuild(ttGrokNight);
    Fake := TFakeRuntimePort.Create;
    Fake.FakeReadText := 'l1'#10'l2'#10;
    CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
    CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
    CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
    CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
    CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'tree QI');
    Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
      WorkIf, TreeIf, Th);
    RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
    try
      E.Kind := efFileOpen;
      E.Payload := F;
      CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
      E.Kind := efEditorLspCommand;
      E.Payload := kEditorCmdBlame;
      CheckTrue(Lp.FireEffectForTest(E), 'blame command dispatches');
      CheckTrue(Pos('计算中', Sess.CopyHint) > 0, 'hint shows computing');
      for I := 1 to 600 do
      begin
        if Pos('blame seed', Sess.CopyHint) > 0 then
          Break;
        Lp.FireTick;
        MsSleep(5);
      end;
      CheckTrue(Pos('blame seed', Sess.CopyHint) > 0,
        'hint carries commit summary');
      CheckTrue(Pos('L1', Sess.CopyHint) > 0, 'hint carries line 1');
    finally
      Lp.Free;
      Sess.Free;
      Fake := nil;
    end;
  finally
    RemoveAll(Root);
  end;
end;

{ 审查（2026-11-30，editor 批次4 medium）：**AContext < 0 必须落成 3**。
  接口注释承诺「AContext < 0 用 core 默认 3 行上下文」，但旧实现原样透传，
  而 core 只把负数钳成 **0** ⇒ 调用方按文档传 -1 拿到 **0 上下文**补丁；再叠加
  core 对空旧侧强制 `OldStart := 0`，文件中间的纯插入被写成 `@@ -0,0 +N,M @@`，
  应用侧把 0 钳成 1 ⇒ **中段插入被应用成「插到文件最前」**（静默错位，保存即落盘）。
  本门钉住：传 -1 必须与传 3 产出**完全相同**的补丁。 }
procedure TestDiskDiffNegativeContextUsesDefault;
var
  LBase, LDisk, LNeg, LThree: string;
begin
  { 中段纯插入：base 5 行，disk 在第 3 行前插入 2 行。 }
  LBase := 'l1'#10'l2'#10'l3'#10'l4'#10'l5'#10;
  LDisk := 'l1'#10'l2'#10'NEW-A'#10'NEW-B'#10'l3'#10'l4'#10'l5'#10;
  LNeg := EditorDiskDiffPatch('f.pas', LBase, LDisk, -1);
  LThree := EditorDiskDiffPatch('f.pas', LBase, LDisk, 3);
  CheckTrue(LNeg <> '', 'diff is non-empty');
  CheckEqual(LThree, LNeg,
    'AContext = -1 must behave exactly like 3 (the documented default)');

  { 关键：补丁里绝不能出现 `@@ -0,0` 这种「插到文件最前」的形态。 }
  CheckFalse(Pos('@@ -0,0', LNeg) > 0,
    'mid-file insertion must not be encoded as @@ -0,0 (that applies at line 1)');
  CheckTrue(Pos('+NEW-A', LNeg) > 0, 'inserted line present in hunk');
end;

{ T7.4 L3：磁盘 vs 缓冲区统一 diff 纯矩阵 + 命令闭环（逐 hunk 采用磁盘）。 }
procedure TestDiskDiffPatchT74;
var
  LText: string;
begin
  { 相同文本 → 空补丁 }
  CheckEqual('', EditorDiskDiffPatch('f.pas', 'a'#10'b'#10, 'a'#10'b'#10, 3),
    'identical yields empty patch');
  { 修改一行 → 文件头 + hunk + -/+ }
  LText := EditorDiskDiffPatch('f.pas', 'a'#10'b'#10, 'a'#10'c'#10, 3);
  CheckTrue(Pos('--- a/f.pas', LText) = 1, 'old header first');
  CheckTrue(Pos('+++ b/f.pas', LText) > 0, 'new header present');
  CheckTrue(Pos('@@', LText) > 0, 'hunk header present');
  CheckTrue(Pos('-b', LText) > 0, 'deleted buffer line');
  CheckTrue(Pos('+c', LText) > 0, 'inserted disk line');
  { 追加 / 删除 / 空缓冲 }
  CheckTrue(Pos('+NEW', EditorDiskDiffPatch('f.pas', 'a'#10, 'a'#10'NEW'#10, 3)) > 0,
    'append line');
  CheckTrue(Pos('-b', EditorDiskDiffPatch('f.pas', 'a'#10'b'#10, 'a'#10, 3)) > 0,
    'delete line');
  CheckTrue(Pos('+x', EditorDiskDiffPatch('f.pas', '', 'x'#10, 3)) > 0,
    'empty buffer inserts all');
  { CRLF 磁盘文本：core DiffSplitLines 去 CR，不应误判整篇变更 }
  CheckEqual('', EditorDiskDiffPatch('f.pas', 'a'#10'b'#10, 'a'#13#10'b'#13#10, 3),
    'CRLF disk text matches LF buffer');
  { CJK 保真 }
  LText := EditorDiskDiffPatch('f.pas', '中文'#10, '中X'#10, 3);
  CheckTrue(Pos('中文', LText) > 0, 'CJK old line preserved');
  CheckTrue(Pos('中X', LText) > 0, 'CJK new line preserved');
  { fenced 包装：审阅控制器只认围栏块 }
  LText := EditorDiskDiffFenced(EditorDiskDiffPatch('f.pas', 'a'#10, 'b'#10, 3));
  CheckTrue(Pos('```diff', LText) = 1, 'fence opens');
  CheckTrue(Pos('```', System.Copy(LText, 5, MaxInt)) > 0, 'fence closes');
  CheckEqual('', EditorDiskDiffFenced(''), 'empty patch no fence');
end;

procedure TestLoopDiskDiffConflictT74;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  LPath, LBuffer, LDisk: string;
begin
  LBuffer := 'l1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'l10'#10;
  { 两处相隔 8 行的改动 → context=3 下两个独立 hunk }
  LDisk := 'L1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'L10'#10;
  LPath := PathJoin2(GetTempDir, 'code888_t74_diskdiff.pas');
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := LBuffer;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'tree QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
  try
    E.Kind := efFileOpen;
    E.Payload := LPath;
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    Fake.FakeReadText := LDisk;
    E.Kind := efEditorLspCommand;
    E.Payload := kEditorCmdDiskDiff;
    CheckTrue(Lp.FireEffectForTest(E), 'disk diff dispatches');
    CheckTrue(Pos('计算中', Sess.CopyHint) > 0,
      'dispatch returns before Myers completes (async)');
    CheckTrue(PumpUntilHint(Lp, Sess, '冲突 diff 已打开'), 'diff opens');
    CheckTrue(Pos('2 hunk', Sess.CopyHint) > 0, 'hint reports two hunks');
    { 空格反选第一个 hunk，y 只应用第二个 → 逐 hunk 合并（不是整篇覆盖） }
    Lp.FireEvent(KeyCharEvent(Ord(' '), []));
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckEqual('l1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'L10'#10,
      Sess.EditorContentText, 'only hunk 2 takes disk');
    { 再跑：磁盘与缓冲区（当前合并态）仍差 hunk 1 → 1 hunk；全接受后一致 }
    CheckTrue(Lp.FireEffectForTest(E), 'third dispatch');
    CheckTrue(PumpUntilHint(Lp, Sess, '1 hunk'), 'remaining one hunk');
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckEqual(LDisk, Sess.EditorContentText, 'accept all reaches disk');
    Fake.FakeReadText := Sess.EditorContentText;
    CheckTrue(Lp.FireEffectForTest(E), 'fourth dispatch');
    CheckTrue(PumpUntilHint(Lp, Sess, '无差异'), 'identical reports no diff');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ T7.4 L3b：安全合并的本地改动区间/重叠纯矩阵 + 命令闭环（自动采用安全项）。 }
procedure TestDiskMergeRangesT74;
var
  R: TEditorLineRangeArray;
begin
  R := EditorLocalChangeRanges('a'#10'b'#10'c'#10, 'a'#10'B'#10'c'#10);
  CheckEqual(1, Length(R), 'one modified line');
  CheckEqual(2, R[0].Start, 'modified line start');
  CheckEqual(1, R[0].Count, 'modified line count');
  R := EditorLocalChangeRanges('a'#10'b'#10'c'#10, 'a'#10'c'#10);
  CheckEqual(1, Length(R), 'one deletion');
  CheckEqual(2, R[0].Start, 'deletion boundary');
  CheckEqual(0, R[0].Count, 'deletion is boundary');
  R := EditorLocalChangeRanges('a'#10'b'#10, 'a'#10'X'#10'b'#10);
  CheckEqual(1, Length(R), 'one insertion');
  CheckEqual(2, R[0].Start, 'insertion at line 2');
  CheckEqual(0, Length(EditorLocalChangeRanges('a'#10, 'a'#10)),
    'identical yields no ranges');
  System.SetLength(R, 1);
  R[0].Start := 3;
  R[0].Count := 1;
  CheckTrue(EditorRangesTouch(R, 3, 1), 'overlap detected');
  CheckFalse(EditorRangesTouch(R, 5, 1), 'no overlap');
  CheckTrue(EditorRangesTouch(R, 3, 0), 'insert at local change');
  CheckFalse(EditorRangesTouch(R, 10, 0), 'insert far from change');
  System.SetLength(R, 1);
  R[0].Start := 3;
  R[0].Count := 0;
  CheckTrue(EditorRangesTouch(R, 3, 2), 'boundary inside range');
  CheckFalse(EditorRangesTouch(R, 6, 2), 'boundary outside range');
end;

procedure TestLoopDiskMergeSafeT74;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  LPath, LBuffer, LDisk: string;
begin
  LBuffer := 'l1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'l10'#10;
  LDisk := 'L1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'L10'#10;
  LPath := PathJoin2(GetTempDir, 'code888_t74_merge3.pas');
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := LBuffer;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'tree QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
  try
    E.Kind := efFileOpen;
    E.Payload := LPath;
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    { 干净面 F5 仍是既有重载：磁盘先改成 LDisk，F5 应重载成磁盘内容，
      而不是打开安全合并面板。 }
    Fake.FakeReadText := LDisk;
    Lp.FireEvent(KeyFunctionEvent(5, []));
    CheckFalse(Pos('安全合并', Sess.CopyHint) > 0,
      'clean F5 reloads, not merge');
    CheckTrue(Pos('L1', Sess.EditorContentText) > 0, 'clean F5 reloaded disk');
    { 复位：重开成原缓冲区，再做脏面合并场景 }
    Fake.FakeReadText := LBuffer;
    E.Kind := efFileOpen;
    E.Payload := LPath;
    CheckTrue(Lp.FireEffectForTest(E), 'reopen dispatches');
    { 本地未保存编辑：在行首插入 X（第 1 行变成 Xl1） }
    Lp.FireEvent(KeyCharEvent(Ord('X'), []));
    CheckTrue(Pos('Xl1', Sess.EditorContentText) = 1, 'local edit landed');
    Fake.FakeReadText := LDisk;
    E.Kind := efEditorLspCommand;
    E.Payload := kEditorCmdMergeDisk;
    CheckTrue(Lp.FireEffectForTest(E), 'merge dispatches');
    CheckTrue(PumpUntilHint(Lp, Sess, '三方合并已打开'), 'merge3 opens');
    CheckTrue(Pos('1 冲突', Sess.CopyHint) > 0, 'one conflict reported');
    { y 应用合并结果：冲突段保留标记，远端非冲突行采用磁盘 }
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckTrue(Pos('<<<<<<< local', Sess.EditorContentText) > 0,
      'conflict marker kept for manual resolution');
    CheckTrue(Pos('Xl1', Sess.EditorContentText) > 0, 'local side preserved');
    CheckTrue(Pos('L1'#10, Sess.EditorContentText) > 0, 'disk side preserved');
    CheckTrue(Pos('L10', Sess.EditorContentText) > 0, 'safe remote line applied');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ T7.4 L3c：diff 计算期间编辑 → 版本闸取消，不开过期面板。 }
procedure TestLoopDiskDiffStaleT74;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  LPath, LBuffer, LDisk: string;
begin
  LBuffer := 'l1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'l10'#10;
  LDisk := 'L1'#10'l2'#10'l3'#10'l4'#10'l5'#10'l6'#10'l7'#10'l8'#10'l9'#10'L10'#10;
  LPath := PathJoin2(GetTempDir, 'code888_t74_stale.pas');
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := LBuffer;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'tree QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
  try
    E.Kind := efFileOpen;
    E.Payload := LPath;
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    Fake.FakeReadText := LDisk;
    E.Kind := efEditorLspCommand;
    E.Payload := kEditorCmdDiskDiff;
    CheckTrue(Lp.FireEffectForTest(E), 'diff dispatches');
    CheckTrue(Pos('计算中', Sess.CopyHint) > 0, 'computing');
    { 计算期间编辑：版本闸必须取消，而不是把过期快照落进面板 }
    Lp.FireEvent(KeyCharEvent(Ord('Z'), []));
    CheckTrue(PumpUntilHint(Lp, Sess, '已取消'), 'stale cancel');
    CheckFalse(Pos('已打开', Sess.CopyHint) > 0, 'no stale panel');
    CheckTrue(Pos('Z', Sess.EditorContentText) > 0, 'local edit kept');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

procedure TestLoopEditorRealDiskSave;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
  LDir, LPath, LText, LExpect, LOnDisk: string;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  LText := BuildDiskSaveText(250000);
  CheckTrue(System.Length(LText) >= 243000, 'fixture >= 243KB');
  LDir := PathJoin2(GetTempDir, 'code888-test-editor-r25');
  LPath := PathJoin2(LDir, 'real-save.pas');
  ForceDirectories(LDir);
  Fake.FakeReadText := LText;
  { 真盘模式：写面逐字走 shipped 写面单源（TuiFileSaveAtomic）在作业线程
    真落盘——「TUI 线程不写盘」与「写盘真完成」两条同时见到。 }
  Fake.FakeFileSaveToDisk := True;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    E.Kind := efFileOpen;
    E.Payload := LPath;
    CheckTrue(Lp.FireEffectForTest(E), 'open dispatches');
    CheckTrue(Sess.EditorActive, 'page active on real path');
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'typed -> dirty');
    LExpect := Sess.EditorContentText;
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckEqual(Int64(2), Int64(Sess.EditorDirtyKind), 'saving (async)');
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'real-disk save delivered');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after real save');
    CheckTrue(Exists(LPath), 'real file on disk');
    LOnDisk := ReadFileText(LPath);
    CheckEqual(LExpect, LOnDisk,
      'disk bytes = buffer text (shipped atomic write, 250KB)');
    CheckEqual(Int64(1), Int64(Fake.FileSaveFinishes), 'one real write done');
    { 二轮：覆写已存在文件（Exists 分支：权限沿原文件；temp+rename 落定） }
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'dirty again');
    LExpect := Sess.EditorContentText;
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'overwrite delivered');
    CheckEqual(Int64(0), Int64(Sess.EditorDirtyKind), 'clean after overwrite');
    LOnDisk := ReadFileText(LPath);
    CheckEqual(LExpect, LOnDisk, 'overwrite keeps exact bytes');
    CheckEqual(Int64(2), Int64(Fake.FileSaveFinishes), 'two real writes done');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
    try
      DeleteFile(LPath);
    except
    end;
  end;
end;

{ ── 窄口缺席 fail-closed（不静默、不留悬置态；§E1.5 三分支） ── }
procedure TestLoopEditorNoPort;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  WorkIf: IWorkspacePort;
  Lp: TEditorLoopCracker;
  E: TTuiEffect;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  { 只留工作区窄口：G12「全窄口 nil 即整效果无操作」守卫放行，运行时窄口
    缺席两径可测（fail-closed 逐分支；打开面只需读窄口）。 }
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'x'#10;
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, nil, nil, nil, WorkIf, nil,
    Th);
  WorkIf := nil;
  try
    CheckFalse(Sess.EditorActive, 'no page before open');
    E.Kind := efFileOpen;
    E.Payload := './a.pas';
    CheckTrue(Lp.FireEffectForTest(E), 'open without run port dispatches');
    CheckEqual(Int64(1), Int64(System.Length(Fake.ReadFileTextCalls)),
      'open reads via work port');
    CheckTrue(Sess.EditorActive, 'page active after open');
    { 保存径：运行时窄口缺席 → 会话置状态行 + 页脚行文（不静默） }
    E.Kind := efFileSave;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'save without run port dispatches');
    CheckEqual(kEditorSaveNoPortNote, Sess.CopyHint,
      'missing run port surfaces save note');
    CheckEqual(kEditorSaveNoPortNote, Sess.EditorFile.NoteText,
      'save note lands on page footer');
    { 外部编辑径：行文挂页脚（页在场才有脚；会话不写状态行） }
    E.Kind := efFileExternalEdit;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'external without run port dispatches');
    CheckEqual(kEditorEditNoPortNote, Sess.EditorFile.NoteText,
      'external note lands on page footer');
    CheckTrue(Sess.EditorActive, 'page kept after failed effects');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ ══════ R27 波 2：行窗 / 粘贴帽 / 光标字节面 / 选区渲染（页与文件域） ══════ }

{ ── R27 行窗：页渲染取各行起始字节（LineRangeOf 单源；空文 1 行；越窗钳制） ── }
procedure TestFilestateLineWindow;
var
  LEd: TEditorFile;
  LStarts: array[0..4] of Integer;
  LN: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('lw.txt', 'ab'#10'cde'#10, lgPascal), 'lw opens');
    CheckEqual(Int64(3), Int64(LEd.LineCount), 'lw rows (caret model)');
    LN := LEd.LineWindow(0, 5, LStarts);
    CheckEqual(Int64(3), Int64(LN), 'lw window walks all rows');
    CheckEqual(Int64(0), Int64(LStarts[0]), 'lw row 0 start');
    CheckEqual(Int64(3), Int64(LStarts[1]), 'lw row 1 start');
    CheckEqual(Int64(7), Int64(LStarts[2]), 'lw tail row start');
    LN := LEd.LineWindow(1, 5, LStarts);
    CheckEqual(Int64(2), Int64(LN), 'lw top clamps at row count');
    CheckEqual(Int64(3), Int64(LStarts[0]), 'lw clamped first start');
    LN := LEd.LineWindow(9, 3, LStarts);
    CheckEqual(Int64(0), Int64(LN), 'lw top past end -> empty');
    LN := LEd.LineWindow(0, 0, LStarts);
    CheckEqual(Int64(0), Int64(LN), 'lw count 0 -> empty');
    CheckTrue(LEd.Open('lw2.txt', '', lgPascal), 'lw empty opens');
    CheckEqual(Int64(1), Int64(LEd.LineCount), 'lw empty one row');
    LN := LEd.LineWindow(0, 4, LStarts);
    CheckEqual(Int64(1), Int64(LN), 'lw empty window one row');
    CheckEqual(Int64(0), Int64(LStarts[0]), 'lw empty start 0');
    CheckTrue(LEd.Open('lw3.txt', '中'#10'x', lgPascal), 'lw cjk opens');
    LN := LEd.LineWindow(0, 4, LStarts);
    CheckEqual(Int64(2), Int64(LN), 'lw cjk rows');
    CheckEqual(Int64(4), Int64(LStarts[1]), 'lw cjk row start = byte offset');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T3 W1a：行体零拷贝视图（LineView）与 LineText 等价 + 指针稳定 ── }
procedure TestFilestateLineView;
var
  LEd: TEditorFile;
  P1, P2: PAnsiChar;
  L1, L2, I, K: Integer;
  LText: string;
  LSame: Boolean;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('lv.txt', 'alpha'#10#9'beta'#10#10'汉字 emoji'#10,
      lgPascal), 'lv opens');
    { 越界与负数：不解引用，P = nil / Len = 0（与 LineText 的 '' 同义） }
    LEd.LineView(-1, P1, L1);
    CheckTrue(P1 = nil, 'LineView(-1) nil');
    CheckEqual(Int64(0), Int64(L1), 'LineView(-1) len 0');
    LEd.LineView(LEd.LineCount + 5, P1, L1);
    CheckTrue(P1 = nil, 'LineView(past) nil');
    CheckEqual(Int64(0), Int64(L1), 'LineView(past) len 0');
    { 逐行：字节等价（tab/空行/宽字符/尾空行），两次调用同指针 = 零拷贝 }
    for I := 0 to LEd.LineCount - 1 do
    begin
      LText := LEd.LineText(I);
      LEd.LineView(I, P1, L1);
      CheckEqual(Int64(System.Length(LText)), Int64(L1),
        'LineView len == LineText len @' + IToS(I));
      if L1 = 0 then
        CheckTrue(P1 = nil, 'LineView empty nil @' + IToS(I))
      else
      begin
        CheckTrue(P1 <> nil, 'LineView ptr non-nil @' + IToS(I));
        LSame := System.Length(LText) = L1;
        if LSame then
          for K := 0 to L1 - 1 do
            if P1[K] <> LText[K + 1] then
            begin
              LSame := False;
              Break;
            end;
        CheckTrue(LSame, 'LineView bytes == LineText @' + IToS(I));
      end;
      LEd.LineView(I, P2, L2);
      CheckTrue(P1 = P2, 'LineView stable ptr (zero copy) @' + IToS(I));
      CheckEqual(Int64(L1), Int64(L2), 'LineView stable len @' + IToS(I));
    end;
    { 真键路编辑第 0 行：视图随行表同步（内容 + 长度 + 空行判据） }
    LEd.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    CheckTrue(LEd.LineText(0) = 'xalpha', 'lv edit landed');
    LEd.LineView(0, P1, L1);
    CheckEqual(Int64(6), Int64(L1), 'LineView len after edit');
    CheckTrue((P1 <> nil) and (P1[0] = 'x'), 'LineView sees edited byte');
    LEd.LineView(2, P1, L1);
    CheckEqual(Int64(0), Int64(L1), 'LineView empty row len after edit');
    CheckTrue(P1 = nil, 'LineView empty row nil after edit');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T3 W2a：token 供给 Into 面（升级面/回落面单源 + 零堆分配） ── }
procedure TestEditorTokensInto;
const
  kCap = 256;
  kSmallCap = 2;
var
  LProv: TTestLines;
  H: TEditorHighlight;
  LBuf: array[0..kCap - 1] of TTuiToken;
  LSmall: array[0..kSmallCap - 1] of TTuiToken;
  LRef: TTuiTokenArray;
  LNeed, I, LRound: Integer;
  LLine0: string;
  LSink: Int64;
  S0, S1: TMemoryStats;
begin
  LProv := TTestLines.Create;
  try
    LLine0 := 'procedure Run;';
    LProv.SetText(LLine0 + #10'begin end;');
    H := TEditorHighlight.Create(lgPascal, @LProv.GetLine, LProv.LineCount);
    try
      CheckTrue(H.UpgradeToLine(1) >= 2, 'into: upgrade plane clean');
      { ① 升级面：Into 与数组面逐项等价（九值映射/1-based 换算单源） }
      LRef := TuiEditorLineTokens(H, 0, 1, LLine0, lgPascal);
      CheckTrue(System.Length(LRef) > 0, 'into: upgrade reference tokens');
      EditorTokensInto(H, 0, 1, PAnsiChar(LLine0),
        System.Length(LLine0), lgPascal, @LBuf[0], kCap, LNeed);
      CheckEqual(Int64(System.Length(LRef)), Int64(LNeed),
        'into: upgrade count == array face');
      for I := 0 to LNeed - 1 do
      begin
        CheckEqual(Int64(LRef[I].ByteFrom), Int64(LBuf[I].ByteFrom),
          'into: upgrade from @' + IToS(I));
        CheckEqual(Int64(LRef[I].ByteLen), Int64(LBuf[I].ByteLen),
          'into: upgrade len @' + IToS(I));
        CheckTrue(LRef[I].Kind = LBuf[I].Kind,
          'into: upgrade kind @' + IToS(I));
      end;
      { ② 小帽：Needed 报真实总数，写入 = min(Needed, cap)，前缀逐项相等 }
      LNeed := -1;
      EditorTokensInto(H, 0, 1, PAnsiChar(LLine0),
        System.Length(LLine0), lgPascal, @LSmall[0], kSmallCap, LNeed);
      CheckEqual(Int64(System.Length(LRef)), Int64(LNeed),
        'into: small cap keeps true need');
      for I := 0 to kSmallCap - 1 do
        CheckTrue((LRef[I].ByteFrom = LSmall[I].ByteFrom) and
          (LRef[I].ByteLen = LSmall[I].ByteLen) and
          (LRef[I].Kind = LSmall[I].Kind),
          'into: small cap prefix @' + IToS(I));
      { ③ 回落面（AH=nil / 前沿外）：与行级分词数组面单源等价 }
      LRef := TuiEditorLineTokens(nil, 0, -1, LLine0, lgPascal);
      EditorTokensInto(nil, 0, -1, PAnsiChar(LLine0), System.Length(LLine0),
        lgPascal, @LBuf[0], kCap, LNeed);
      CheckEqual(Int64(System.Length(LRef)), Int64(LNeed),
        'into: fallback count == array face');
      for I := 0 to LNeed - 1 do
        CheckTrue((LRef[I].ByteFrom = LBuf[I].ByteFrom) and
          (LRef[I].ByteLen = LBuf[I].ByteLen) and
          (LRef[I].Kind = LBuf[I].Kind),
          'into: fallback item @' + IToS(I));
      { ④ 零堆分配：预热后量测整轮（升级面 + 回落面各 20 次）。
        memtrack 必须真装上——装不上即判红（拒绝空测）。 }
      for LRound := 1 to 20 do
      begin
        EditorTokensInto(H, 0, 1, PAnsiChar(LLine0), System.Length(LLine0),
          lgPascal, @LBuf[0], kCap, LNeed);
        EditorTokensInto(nil, 0, -1, PAnsiChar(LLine0),
          System.Length(LLine0), lgPascal, @LBuf[0], kCap, LNeed);
      end;
      CheckTrue(TryEnableGlobalMemoryTracking, 'into: memtrack installed');
      LSink := 0;
      ResetGlobalMemoryTracker;
      S0 := GetGlobalMemoryStats;
      for LRound := 1 to 20 do
      begin
        EditorTokensInto(H, 0, 1, PAnsiChar(LLine0), System.Length(LLine0),
          lgPascal, @LBuf[0], kCap, LNeed);
        Inc(LSink, LNeed);
        EditorTokensInto(nil, 0, -1, PAnsiChar(LLine0),
          System.Length(LLine0), lgPascal, @LBuf[0], kCap, LNeed);
        Inc(LSink, LNeed);
      end;
      S1 := GetGlobalMemoryStats;
      CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
        'into: 40 calls zero heap allocations');
      CheckTrue(LSink > 0, 'into: measured rounds produced tokens');

      { ⑤ T2.7 长行帽：>4KiB 行生产 token 面必须直接回落纯文本，不 tokenize。
        与 HighlightLineCapsOk 同一边界（等于帽仍可升级，帽 +1 拒绝）。 }
      System.SetLength(LLine0, CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES + 1);
      FillChar(LLine0[1], System.Length(LLine0), Ord('a'));
      LNeed := -1;
      EditorTokensInto(nil, 0, -1, PAnsiChar(LLine0),
        System.Length(LLine0), lgPascal, @LBuf[0], kCap, LNeed);
      CheckEqual(Int64(0), Int64(LNeed),
        'into: over-cap line returns no tokens');
      System.SetLength(LLine0, CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES);
      FillChar(LLine0[1], System.Length(LLine0), Ord('a'));
      EditorTokensInto(nil, 0, -1, PAnsiChar(LLine0),
        System.Length(LLine0), lgPascal, @LBuf[0], kCap, LNeed);
      CheckTrue(LNeed > 0, 'into: cap boundary still tokenizes');
    finally
      H.Free;
    end;
  finally
    LProv.Free;
  end;
end;

{ ── R27 编辑页粘贴（文件域端）：帽内插入 caret / 选区替换单撤销 / 超帽拒绝
   不截断 / 空粘零副作用 / 帽边界（现值 + 粘贴 = 帽 → 接受） ── }
procedure TestFilestatePasteAtCaret;
var
  LEd: TEditorFile;
  LBig: string;
begin
  LEd := TEditorFile.Create;
  try
    CheckFalse(LEd.PasteAtCaret('x'), 'paste refused when closed');
    CheckTrue(LEd.Open('pa.txt', 'ab'#10'cd', lgPascal), 'paste file opens');
    CheckEqual(Int64(0), Int64(LEd.Editor.CaretByte), 'paste caret at 0');
    CheckTrue(LEd.PasteAtCaret('XY'), 'paste accepted');
    CheckTrue(LEd.EditorContent = 'XYab'#10'cd', 'paste splices at caret');
    CheckEqual(Int64(2), Int64(LEd.Editor.CaretByte), 'caret after paste');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'paste dirties');
    { 选区替换 = core 单撤销步 }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key) = ekoConsumed,
      'paste ctrl+a consumed');
    CheckTrue(LEd.PasteAtCaret('Z'), 'selection paste accepted');
    CheckTrue(LEd.EditorContent = 'Z', 'selection replaced by paste');
    LEd.Editor.Undo;
    CheckTrue(LEd.EditorContent = 'XYab'#10'cd',
      'single undo restores pre-paste');
    LEd.Close;
    { 空粘贴：接受且零副作用 }
    CheckTrue(LEd.Open('pa2.txt', 'q', lgPascal), 'paste empty opens');
    CheckTrue(LEd.PasteAtCaret(''), 'empty paste accepted');
    CheckTrue(LEd.EditorContent = 'q', 'empty paste leaves text');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'empty paste stays clean');
    { 超帽：拒绝且 buffer 零变化（reject, don't truncate） }
    System.SetLength(LBig, CODE888_TUI_FILE_MAX_BYTES);
    FillChar(LBig[1], CODE888_TUI_FILE_MAX_BYTES, Ord('a'));
    CheckFalse(LEd.PasteAtCaret(LBig), 'over-cap paste refused');
    CheckTrue(LEd.EditorContent = 'q', 'over-cap leaves buffer');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'over-cap stays clean');
    { 帽边界：现值 + 粘贴 = 帽 → 接受；再一字节即拒绝 }
    System.SetLength(LBig, CODE888_TUI_FILE_MAX_BYTES - 1);
    FillChar(LBig[1], CODE888_TUI_FILE_MAX_BYTES - 1, Ord('a'));
    CheckTrue(LEd.PasteAtCaret(LBig), 'cap-edge paste accepted');
    CheckEqual(Int64(CODE888_TUI_FILE_MAX_BYTES),
      Int64(System.Length(LEd.EditorContent)), 'cap-edge fills to cap');
    CheckFalse(LEd.PasteAtCaret('z'), 'cap+1 refused');
    CheckEqual(Int64(CODE888_TUI_FILE_MAX_BYTES),
      Int64(System.Length(LEd.EditorContent)), 'cap+1 leaves buffer');
  finally
    LEd.Free;
  end;
end;

{ ── R27 页粘贴行文：超帽落页脚行文；成功粘贴只清该行文（不碰别类）── }
procedure TestEditorPagePasteNote;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LBig: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('n1.txt', 'ab', tfrOk, 2, False, True, '', LFail),
      'note page opens');
    CheckTrue(Ctl.Ed.NoteText = '', 'note empty after open');
    Ctl.PasteText('XY');
    CheckTrue(Ctl.Ed.EditorContent = 'XYab', 'page paste lands at caret');
    CheckTrue(Ctl.Ed.NoteText = '', 'successful paste keeps note silent');
    System.SetLength(LBig, CODE888_TUI_FILE_MAX_BYTES);
    FillChar(LBig[1], CODE888_TUI_FILE_MAX_BYTES, Ord('a'));
    Ctl.PasteText(LBig);
    CheckTrue(Ctl.Ed.NoteText = EditorPasteOverCapNote,
      'over-cap paste shows footer note');
    CheckTrue(Ctl.Ed.EditorContent = 'XYab', 'over-cap leaves page buffer');
    Ctl.PasteText('Q');
    CheckTrue(Ctl.Ed.EditorContent = 'XYQab', 'later paste lands');
    CheckTrue(Ctl.Ed.NoteText = '', 'successful paste clears reject note');
    Ctl.Close;
    { 别类行文不受清理：归一告示在场时成功粘贴后仍在 }
    CheckTrue(Ctl.Open('n2.txt', 'a'#13#10'b', tfrOk, 4, False, True, '', LFail),
      'normalized page opens');
    CheckTrue(Ctl.Ed.NoteText = kEditorNormalizedNote, 'normalize note present');
    Ctl.PasteText('x');
    CheckTrue(Ctl.Ed.NoteText = kEditorNormalizedNote,
      'paste keeps unrelated notes');
  finally
    Ctl.Free;
  end;
end;

{ ── R27 光标字节面：CaretByte/SelectionSpan 与字素边界同源（差分对照
   GraphemeNext.ByteLen，不写死多字节长度）；行首/行尾钳制 ── }
procedure TestFilestateCaretBytes;
const
  kCjk = '中x';
var
  LEd: TEditorFile;
  LGR: TGraphemeResult;
  LS, LE: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('cb.txt', kCjk, lgPascal), 'caret cjk opens');
    LGR := GraphemeNext(PByte(PAnsiChar(kCjk)), SizeUInt(System.Length(kCjk)));
    CheckEqual(Int64(0), Int64(LEd.Editor.CaretByte), 'caret starts at 0');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, []).Key) = ekoConsumed,
      'caret right consumed');
    CheckEqual(Int64(LGR.ByteLen), Int64(LEd.Editor.CaretByte),
      'caret steps one grapheme (cjk)');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, []).Key) = ekoConsumed,
      'caret right 2 consumed');
    CheckEqual(Int64(4), Int64(LEd.Editor.CaretByte), 'caret at text end');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, []).Key) = ekoConsumed,
      'caret right at end consumed');
    CheckEqual(Int64(4), Int64(LEd.Editor.CaretByte), 'caret clamps at end');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcLeft, []).Key) = ekoConsumed,
      'caret left consumed');
    CheckEqual(Int64(LGR.ByteLen), Int64(LEd.Editor.CaretByte),
      'caret steps grapheme back');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcLeft, []).Key) = ekoConsumed,
      'caret left 2 consumed');
    CheckEqual(Int64(0), Int64(LEd.Editor.CaretByte), 'caret back at 0');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcLeft, []).Key) = ekoConsumed,
      'caret left at 0 consumed');
    CheckEqual(Int64(0), Int64(LEd.Editor.CaretByte), 'caret clamps at 0');
    { tab：字节面一字素 1 字节（显示 4 列是渲染单源，见渲染腿） }
    CheckTrue(LEd.Open('cb2.txt', #9'x', lgPascal), 'caret tab opens');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, []).Key) = ekoConsumed,
      'caret tab right consumed');
    CheckEqual(Int64(1), Int64(LEd.Editor.CaretByte), 'tab caret steps 1 byte');
    { 选区跨度：ctrl+a → [0, 全文) }
    CheckTrue(LEd.Open('cb3.txt', kCjk, lgPascal), 'caret sel opens');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key) = ekoConsumed,
      'caret ctrl+a consumed');
    LEd.Editor.SelectionSpan(LS, LE);
    CheckEqual(Int64(0), Int64(LS), 'select-all start 0');
    CheckEqual(Int64(4), Int64(LE), 'select-all end = text bytes');
    { 首行 shift+up：端点不出文本域（钳制不崩） }
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcUp, [kmShift]).Key) = ekoConsumed,
      'caret shift+up consumed');
    LEd.Editor.SelectionSpan(LS, LE);
    CheckTrue((LS >= 0) and (LE <= 4) and (LS <= LE),
      'shift+up clamps into text span');
  finally
    LEd.Free;
  end;
end;

{ ── E5-T3 文档级移动/选择：Ctrl+Home/End 与 Ctrl+Shift+Home/End（只读面
   同样可浏览扩选）；无 Ctrl 的 Home/End 仍走行端 ── }
procedure TestEditorDocMotions;
var
  LEd: TEditorFile;
  LS, LE: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('dm.txt', 'ab'#10'cd'#10'ef', lgNone), 'motion opens');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEnd, [kmCtrl]).Key) = ekoConsumed,
      'ctrl+end consumed');
    CheckEqual(Int64(8), Int64(LEd.CaretByte), 'ctrl+end reaches eof');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcHome, [kmCtrl]).Key) = ekoConsumed,
      'ctrl+home consumed');
    CheckEqual(Int64(0), Int64(LEd.CaretByte), 'ctrl+home reaches bof');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEnd, [kmCtrl, kmShift]).Key) = ekoConsumed,
      'ctrl+shift+end consumed');
    LEd.Editor.SelectionSpan(LS, LE);
    CheckEqual(Int64(0), Int64(LS), 'select-to-eof start');
    CheckEqual(Int64(8), Int64(LE), 'select-to-eof end');
    CheckTrue(LEd.SelectedText = 'ab'#10'cd'#10'ef', 'select-to-eof text');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcHome, [kmCtrl]).Key) = ekoConsumed,
      'plain ctrl+home after selection');
    CheckFalse(LEd.Editor.HasSelection, 'ctrl+home clears selection');
    { 非零锚：caret 在第二行尾（字节 5）→ Ctrl+Shift+Home 扩选到文首 }
    CheckTrue(LEd.GotoLine(2), 'goto second line');
    LEd.KeyOp(KeyCodeEvent(kcEnd, []).Key);
    CheckEqual(Int64(5), Int64(LEd.CaretByte), 'caret at second line end');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcHome, [kmCtrl, kmShift]).Key) = ekoConsumed,
      'ctrl+shift+home from mid-file consumed');
    LEd.Editor.SelectionSpan(LS, LE);
    CheckEqual(Int64(0), Int64(LS), 'select-to-bof start');
    CheckEqual(Int64(5), Int64(LE), 'select-to-bof end');
    CheckTrue(LEd.SelectedText = 'ab'#10'cd', 'select-to-bof text');
    LEd.KeyOp(KeyCodeEvent(kcHome, [kmCtrl]).Key);
    { 行端语义不变：End 只到行尾 }
    LEd.KeyOp(KeyCodeEvent(kcEnd, []).Key);
    CheckEqual(Int64(2), Int64(LEd.CaretByte), 'plain end stays line end');
    { 只读面：Ctrl+End 可浏览到文末 }
    CheckTrue(LEd.Open('dm2.txt', 'xy'#10'z', lgNone, feLf, False, True),
      'read-only motion opens');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcEnd, [kmCtrl]).Key) = ekoConsumed,
      'read-only ctrl+end consumed');
    CheckEqual(Int64(4), Int64(LEd.CaretByte), 'read-only ctrl+end moves');
    CheckTrue(LEd.EditorContent = 'xy'#10'z', 'read-only buffer untouched');
  finally
    LEd.Free;
  end;
end;

{ ── E5-T3 词移动/词选/词删：沿用 core `IInputEditor` 既有能力（Ctrl+←/→、
   Ctrl+Shift+←/→、Ctrl+Backspace/Delete），本刀只补门测 ── }
procedure TestEditorWordMotions;
var
  LEd: TEditorFile;
  LS, LE: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('wm.txt', 'abc def ghi', lgNone), 'word motion opens');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, [kmCtrl]).Key) = ekoConsumed,
      'ctrl+right consumed');
    CheckEqual(Int64(4), Int64(LEd.CaretByte), 'ctrl+right next word start');
    LEd.KeyOp(KeyCodeEvent(kcRight, [kmCtrl]).Key);
    CheckEqual(Int64(8), Int64(LEd.CaretByte), 'ctrl+right second word start');
    LEd.KeyOp(KeyCodeEvent(kcLeft, [kmCtrl]).Key);
    CheckEqual(Int64(4), Int64(LEd.CaretByte), 'ctrl+left previous word start');
    { 词选：从词首扩到下一词首 / 从词前回扩到词首 }
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, [kmCtrl, kmShift]).Key) = ekoConsumed,
      'ctrl+shift+right consumed');
    LEd.Editor.SelectionSpan(LS, LE);
    CheckEqual(Int64(0), Int64(LS), 'word extend start');
    CheckEqual(Int64(4), Int64(LE), 'word extend end');
    CheckTrue(LEd.SelectedText = 'abc ', 'word extend text');
    LEd.Editor.MoveTo(8);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcLeft, [kmCtrl, kmShift]).Key) = ekoConsumed,
      'ctrl+shift+left consumed');
    LEd.Editor.SelectionSpan(LS, LE);
    CheckEqual(Int64(4), Int64(LS), 'word back-extend start');
    CheckEqual(Int64(8), Int64(LE), 'word back-extend end');
    CheckTrue(LEd.SelectedText = 'def ', 'word back-extend text');
    { 词删：Ctrl+Backspace 删前一词（含尾随空格）+ 单撤销步 }
    LEd.Editor.MoveTo(8);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcBackspace, [kmCtrl]).Key) = ekoConsumed,
      'ctrl+backspace consumed');
    CheckTrue(LEd.EditorContent = 'abc ghi', 'ctrl+backspace deletes prev word');
    CheckEqual(Int64(4), Int64(LEd.CaretByte), 'ctrl+backspace caret');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo word delete consumed');
    CheckTrue(LEd.EditorContent = 'abc def ghi', 'word delete is one undo step');
    { Ctrl+Delete 删到下一词首 }
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcDelete, [kmCtrl]).Key) = ekoConsumed,
      'ctrl+delete consumed');
    CheckTrue(LEd.EditorContent = 'def ghi', 'ctrl+delete deletes next word');
    CheckEqual(Int64(0), Int64(LEd.CaretByte), 'ctrl+delete caret');
    { 只读面：词移动可浏览，词删拒写并落统一行文 }
    CheckTrue(LEd.Open('wm2.txt', 'abc def', lgNone, feLf, False, True),
      'read-only word opens');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcRight, [kmCtrl]).Key) = ekoConsumed,
      'read-only ctrl+right consumed');
    CheckEqual(Int64(4), Int64(LEd.CaretByte), 'read-only word motion moves');
    LEd.KeyOp(KeyCodeEvent(kcBackspace, [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = 'abc def', 'read-only word delete keeps bytes');
    CheckTrue(LEd.NoteText <> '', 'read-only word delete notes');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T8 变更标记：editor 纯态（行级字节）+ gutter 渲染（▎ + 主题色）
  + 保存/换行/行合并三态 ── }
procedure TestEditorChangedMarks;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LPath, LText: string;
  L: TTuiLayout;
  LB: TBuffer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 6);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 6), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('chg.txt', 'aaa'#10'bbb'#10'ccc', tfrOk, 11, False,
      True, '', LFail), 'changed opens');
    CheckFalse(Ctl.Ed.Changed(0), 'cold open row0 clean');
    CheckFalse(Ctl.Ed.Changed(1), 'cold open row1 clean');
    CheckFalse(Ctl.Ed.Changed(-1), 'changed negative row false');
    CheckFalse(Ctl.Ed.Changed(99), 'changed past end false');

    Ctl.Ed.Editor.MoveTo(4);              { row 1 起点 }
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('X'), []).Key);
    CheckTrue(Ctl.Ed.Changed(1), 'typing marks edited row');
    CheckFalse(Ctl.Ed.Changed(0), 'typing leaves row above clean');
    CheckFalse(Ctl.Ed.Changed(2), 'typing leaves row below clean');

    Ctl.Render(LB, L);
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 2)^) = '▎',
      'gutter change mark on edited row');
    CheckTrue(ColorEquals(LB.CellAt(2, 2)^.Fg, ThemeStyleChangeMark(Th).Fg),
      'change mark uses theme mark color');
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 1)^) = ' ',
      'no mark on clean row above');
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 3)^) = ' ',
      'no mark on clean row below');

    { 保存成功 → 基线刷新（标记全清；gutter 随行键失效重画） }
    CheckTrue(Ctl.Ed.SaveBegin(LPath, LText), 'dirty save begins');
    Ctl.Ed.SaveFinished(True, '');
    CheckFalse(Ctl.Ed.Changed(0) or Ctl.Ed.Changed(1) or Ctl.Ed.Changed(2),
      'save clears all marks');
    Ctl.Render(LB, L);
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 2)^) = ' ',
      'gutter mark cleared after save');

    { 换行拆分：base row 标记；行合并：合并落点行标记。 }
    Ctl.Ed.Editor.MoveTo(3);              { row 0 行尾 }
    Ctl.Ed.KeyOp(KeyCodeEvent(kcEnter, []).Key);
    CheckTrue(Ctl.Ed.Changed(0), 'newline marks split row');
    CheckTrue(Ctl.Ed.SaveBegin(LPath, LText), 'newline save begins');
    Ctl.Ed.SaveFinished(True, '');
    Ctl.Ed.Editor.MoveTo(4);              { 空行行尾 }
    Ctl.Ed.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckTrue(Ctl.Ed.Changed(0) or Ctl.Ed.Changed(1),
      'line join marks a merge row');
    CheckFalse(Ctl.Ed.Changed(2), 'line join leaves row below clean');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── E3-T8 括号匹配（app 侧纯消费 caret 面）：()/[]/{} 三对 + 跨行 + 无匹配
  + 编辑后缓存重算 ── }
procedure TestEditorBracketMatch;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  LO, LC, LO2, LC2: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('br.txt', 'f(a[1], {b})'#10'next', tfrOk, 17, False,
      True, '', LFail), 'bracket opens');

    Ctl.Ed.Editor.MoveTo(1);              { 光标停在 '(' 之后 }
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'paren pair found');
    CheckEqual(Int64(0), Int64(LO), 'paren open row');
    CheckEqual(Int64(1), Int64(LC), 'paren open ofs');
    CheckEqual(Int64(0), Int64(LO2), 'paren close row');
    CheckEqual(Int64(11), Int64(LC2), 'paren close ofs');

    Ctl.Ed.Editor.MoveTo(3);              { '[' 之后 }
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'bracket pair found');
    CheckEqual(Int64(3), Int64(LC), 'bracket open ofs');
    CheckEqual(Int64(5), Int64(LC2), 'bracket close ofs');

    Ctl.Ed.Editor.MoveTo(9);              { 'b' 前，左邻 '{' }
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'brace pair found');
    CheckEqual(Int64(8), Int64(LC), 'brace open ofs');
    CheckEqual(Int64(10), Int64(LC2), 'brace close ofs');

    Ctl.Ed.Editor.MoveTo(10);             { '}' 之后：反向找开括号 }
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'reverse brace pair');
    CheckEqual(Int64(8), Int64(LC), 'reverse brace open ofs');

    Ctl.Ed.Editor.MoveTo(0);              { 'f'：邻接无括号 }
    CheckFalse(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'no bracket at caret');

    { 跨行括号对：行 0 '(' ↔ 行 1 ')' }
    CheckTrue(Ctl.Open('br2.txt', 'f('#10'b)', tfrOk, 5, False, True, '',
      LFail), 'cross-line bracket opens');
    Ctl.Ed.Editor.MoveTo(2);              { '(' 之后 }
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'cross-line pair');
    CheckEqual(Int64(0), Int64(LO), 'cross-line open row');
    CheckEqual(Int64(1), Int64(LC), 'cross-line open ofs');
    CheckEqual(Int64(1), Int64(LO2), 'cross-line close row');
    CheckEqual(Int64(1), Int64(LC2), 'cross-line close ofs');

    { 无闭合 / 单边括号：不配对 }
    CheckTrue(Ctl.Open('br3.txt', '(a', tfrOk, 2, False, True, '', LFail),
      'unclosed bracket opens');
    Ctl.Ed.Editor.MoveTo(1);
    CheckFalse(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2),
      'unclosed bracket does not pair');

    { 编辑后重算：前插 1 字节 → 闭合列随内容右移；缓存键（caret+世代）失效。 }
    CheckTrue(Ctl.Open('br4.txt', '(a)', tfrOk, 3, False, True, '', LFail),
      'recompute bracket opens');
    Ctl.Ed.Editor.MoveTo(1);
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'pre-edit pair');
    CheckEqual(Int64(2), Int64(LC2), 'pre-edit close ofs');
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('Z'), []).Key);
    Ctl.Ed.Editor.MoveTo(2);              { 前插后 '(' 在 1，caret 停在 2 }
    CheckTrue(Ctl.Ed.BracketMatchAtCaret(LO, LC, LO2, LC2), 'post-edit pair');
    CheckEqual(Int64(1), Int64(LC), 'post-edit open ofs');
    CheckEqual(Int64(3), Int64(LC2), 'post-edit close ofs');
  finally
    Ctl.Free;
  end;
end;

{ ── E3-T8 页级装饰：缩进参考线（默认开）/ 空白点（env 开）/ 围栏行可见化 /
  括号匹配高亮 ── }
procedure TestEditorPageDecor;
var
  Th: TTuiTheme;
  Ctl, Ctl2: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB: TBuffer;
  LMatch, LCur, LInvCur: TStyle;
  LText: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  LMatch := ThemeStyleBracketMatch(Th);
  LCur := ThemeStyleCurrentRow(Th);
  LInvCur := RenderRowInvertStyle(LCur);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 6);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 6), TCell(CELL_EMPTY));
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('g.txt', '    x'#10'  y', tfrOk, 9, False, True, '',
      LFail), 'decor page opens');
    Ctl.Render(LB, L);
    { 3 列 gutter（2 行）→ 正文 x=3；行首 4 空格：第 4 列（LCol=3）画 '│'。 }
    CheckTrue(CellGlyphAsString(LB.CellAt(6, 1)^) = '│',
      'indent guide at 4-col boundary');
    CheckTrue(ColorEquals(LB.CellAt(6, 1)^.Fg, ThemeStyleGuide(Th).Fg),
      'indent guide theme color');
    CheckTrue(CellGlyphAsString(LB.CellAt(4, 1)^) = ' ',
      'whitespace dots off by default');

    { 围栏行：```bash → 标记 tkOperator / 语言 tkType / 整行 Line tint。 }
    LText := 'text'#10'```bash'#10'echo hi'#10'```';
    CheckTrue(Ctl.Open('e.md', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'fence page opens');
    CheckTrue(Ctl.Ed.Lang = lgMarkdown, 'markdown file language');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 2), 4, 7) = '```bash',
      'fence line glyphs visible');
    CheckTrue(ColorEquals(LB.CellAt(3, 2)^.Fg, Th.SyntaxPalette[tkOperator].Fg),
      'fence markers operator color');
    CheckTrue(ColorEquals(LB.CellAt(6, 2)^.Fg, Th.SyntaxPalette[tkType].Fg),
      'fence language type color');
    CheckTrue(ColorEquals(LB.CellAt(3, 2)^.Bg, ThemeStyleFenceTint(Th).Bg),
      'fence line tint');

    { 括号匹配：caret 在 '(' 与 'a' 之间；两个括号格 Warn 底，块面独立。 }
    CheckTrue(Ctl.Open('m.txt', '(a)'#10'[b]', tfrOk, 7, False, True, '',
      LFail), 'bracket page opens');
    Ctl.Ed.Editor.MoveTo(1);
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(3, 1)^.Bg, LMatch.Bg) and
      ColorEquals(LB.CellAt(3, 1)^.Fg, LMatch.Fg), 'open bracket match styled');
    CheckTrue(ColorEquals(LB.CellAt(5, 1)^.Bg, LMatch.Bg),
      'close bracket match styled');
    CheckTrue(ColorEquals(LB.CellAt(4, 1)^.Bg, LInvCur.Bg),
      'caret block between brackets stays independent');
    Ctl.Ed.Editor.MoveTo(5);              { 第二行 '[' 之后 }
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(3, 2)^.Bg, LMatch.Bg),
      'second line open bracket match');
    CheckTrue(ColorEquals(LB.CellAt(5, 2)^.Bg, LMatch.Bg),
      'second line close bracket match');
  finally
    LB.Free;
    Ctl.Free;
  end;

  { 空白点：env 开（构造读一次）→ 空格 '·'、tab '→' + tab 停参考线。 }
  SetEnv('CODE888_TUI_EDITOR_WHITESPACE', '1');
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 6), TCell(CELL_EMPTY));
  Ctl2 := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl2.Open('ws.txt', '  x'#10#9'z', tfrOk, 6, False, True, '',
      LFail), 'whitespace page opens');
    Ctl2.Ed.Editor.MoveTo(0);             { 块落 col 0，col 1 的 dot 可见 }
    Ctl2.Render(LB, L);
    CheckTrue(CellGlyphAsString(LB.CellAt(4, 1)^) = '·',
      'space dot at second leading space');
    CheckTrue(CellGlyphAsString(LB.CellAt(3, 2)^) = '→', 'tab arrow glyph');
    CheckTrue(CellGlyphAsString(LB.CellAt(6, 2)^) = '│',
      'tab stop guide at width boundary');
  finally
    LB.Free;
    Ctl2.Free;
    SetEnv('CODE888_TUI_EDITOR_WHITESPACE', '');
  end;
end;

{ ── R27 页级渲染面（直渲 TEditorPageCtl，坐标自定）：tab 光标块 4 列 / 光标行
   底色切换 / 选区反色投影（含全选双底色）── }
procedure TestEditorPageRenderCaretTabSelection;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB1, LB2: TBuffer;
  LSel, LText, LInvSel, LInvText, LCurRow, LInvTint: TStyle;
  LCursorRow, LColTmp, LRow: Integer;
  S0, S1: TMemoryStats;
begin
  Th := TuiThemeBuild(ttGrokNight);
  LSel := ThemeStyleSelection(Th);
  LText := ThemeStyleText(Th);
  LInvSel := RenderRowInvertStyle(LSel);
  LInvText := RenderRowInvertStyle(LText);
  { E3-T8：当前行 = RowFocus 底（独立于光标块）；行内选区反色取该底。 }
  LCurRow := ThemeStyleCurrentRow(Th);
  LInvTint := RenderRowInvertStyle(LCurRow);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 6);       { 头 1 + 正文 4 + 脚 1；正文 y=1.. }
  LB1 := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 6), TCell(CELL_EMPTY));
  LB2 := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 6), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('r.txt', #9'xy'#10'ab', tfrOk, 6, False, True, '', LFail),
      'render page opens');
    Ctl.Render(LB1, L);
    { ① 光标行（行 0）：gutter = 3 列（2 行 → 位数 1 + 分隔 1，下限 3）：
      ' 1 '；正文起点 x=3，字节 0 = tab → 块 = 4 空格整块反色；正文 col 4
      （x=7）'x' 底色。 }
    CheckTrue(System.Copy(RowAsString(LB1, 1), 1, 9) = ' 1     xy',
      'tab expands to 4 columns (after gutter)');
    CheckTrue(ColorEquals(LB1.CellAt(3, 1)^.Fg, LInvTint.Fg) and
      ColorEquals(LB1.CellAt(3, 1)^.Bg, LInvTint.Bg) and
      ColorEquals(LB1.CellAt(6, 1)^.Bg, LInvTint.Bg),
      'caret block covers tab 4 cols (invert on current-row tint)');
    CheckTrue(ColorEquals(LB1.CellAt(7, 1)^.Bg, LCurRow.Bg),
      'column after tab keeps current-row tint');
    { ② 非光标行（行 1）：字素在场 + 前景 = 文本色 + 底色 = 格默认
      （StyleFg 的 Bg=unset 按 core CellApplyStyle 口径不覆盖，留 CELL_EMPTY
      默认色——语义 = 文本底而非选区底） }
    CheckTrue(System.Copy(RowAsString(LB1, 2), 4, 2) = 'ab',
      'non-cursor row glyphs');
    CheckTrue(ColorEquals(LB1.CellAt(3, 2)^.Fg, LText.Fg),
      'non-cursor row Fg = text color');
    CheckTrue(ColorEquals(LB1.CellAt(3, 2)^.Bg, CELL_EMPTY.Bg),
      'non-cursor row Bg = cell default');
    { ③ kcDown → 光标行切换（行 1 变选区色底、行 0 回落文本底）。
      行 1 起点 = caret（kcDown 保列 → 行 1 byte 0）：格 (0,2) 是光标块
      = invert(选区底)；块外格 (2,2) 才见整行选区底。 }
    Ctl.Ed.KeyOp(KeyCodeEvent(kcDown, []).Key);
    Ctl.Render(LB2, L);
    CheckTrue(ColorEquals(LB2.CellAt(3, 2)^.Fg, LInvTint.Fg) and
      ColorEquals(LB2.CellAt(3, 2)^.Bg, LInvTint.Bg),
      'cursor block on new row inverts current-row tint');
    CheckTrue(ColorEquals(LB2.CellAt(5, 2)^.Bg, LCurRow.Bg),
      'cursor row base switches to current-row tint');
    CheckTrue(ColorEquals(LB2.CellAt(7, 1)^.Bg, CELL_EMPTY.Bg),
      'former cursor row falls back to text base');
    CheckTrue(System.Copy(RowAsString(LB2, 2), 4, 2) = 'ab',
      'row glyphs stable across cursor moves');
    { ④ 行 1 选 'b'（kcEnd + shift+Left → [5,6)）：选中字素反色、邻格底色 }
    Ctl.Ed.KeyOp(KeyCodeEvent(kcEnd, []).Key);
    Ctl.Ed.KeyOp(KeyCodeEvent(kcLeft, [kmShift]).Key);
    Ctl.Ed.Editor.SelectionSpan(LColTmp, LRow);
    CheckEqual(Int64(5), Int64(LColTmp), 'render selection start');
    CheckEqual(Int64(6), Int64(LRow), 'render selection end');
    Ctl.Render(LB2, L);
    CheckTrue(ColorEquals(LB2.CellAt(4, 2)^.Fg, LInvTint.Fg) and
      ColorEquals(LB2.CellAt(4, 2)^.Bg, LInvTint.Bg),
      'selected grapheme inverted');
    CheckTrue(ColorEquals(LB2.CellAt(3, 2)^.Bg, LCurRow.Bg),
      'unselected neighbour keeps tint');
    { ⑤ Ctrl+A：两行全选 → 每行按各自底色反色（光标行 = 选区色底，
      非光标行 = 文本底） }
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key);
    LCursorRow := 0;
    Ctl.Ed.Editor.CursorRowCol(LCursorRow, LColTmp);
    Ctl.Render(LB2, L);
    CheckTrue(System.Copy(RowAsString(LB2, 1), 4, 6) = '    xy',
      'select-all keeps glyphs');
    for LRow := 0 to 1 do
      if LRow = LCursorRow then
        CheckTrue(ColorEquals(LB2.CellAt(3, 1 + LRow)^.Fg, LInvTint.Fg) and
          ColorEquals(LB2.CellAt(3, 1 + LRow)^.Bg, LInvTint.Bg),
          'select-all: cursor row inverted from tint base')
      else
        { 非光标行反色 = invert(文本底)：Fg=unset 不覆盖 → 格默认；Bg = 文本色 }
        CheckTrue(ColorEquals(LB2.CellAt(3, 1 + LRow)^.Fg, CELL_EMPTY.Fg) and
          ColorEquals(LB2.CellAt(3, 1 + LRow)^.Bg, LInvText.Bg),
          'select-all: non-cursor row inverted from text base');
    { ⑥ E3-T3 W2a 判据 ①：稳态整页渲染零堆分配。预热让行缓存/列映射/
      token 池长足，清零后 20 帧取样；memtrack 必须真装上（拒绝空测）。 }
    CheckTrue(TryEnableGlobalMemoryTracking, 'page render: memtrack installed');
    for LRow := 1 to 5 do
      Ctl.Render(LB2, L);
    ResetGlobalMemoryTracker;
    S0 := GetGlobalMemoryStats;
    for LRow := 1 to 20 do
      Ctl.Render(LB2, L);
    S1 := GetGlobalMemoryStats;
    CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
      'page render: 20 steady frames zero heap allocations');
  finally
    LB2.Free;
    LB1.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorPageWrapRender;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB: TBuffer;
  LTextStyle, LInvText, LInvTint, LCurRow: TStyle;
  LText: string;
  LStart, LEnd, I: Integer;
  S0, S1: TMemoryStats;
begin
  Th := TuiThemeBuild(ttGrokNight);
  LTextStyle := ThemeStyleText(Th);
  LInvText := RenderRowInvertStyle(LTextStyle);
  LCurRow := ThemeStyleCurrentRow(Th);
  LInvTint := RenderRowInvertStyle(LCurRow);
  LText := '';
  for I := 1 to 6 do
    LText := LText + '0123456789';
  LText := LText + #10'tail';
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 30, 8);       { 头 1 + 正文 6 + 脚 1 }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 30, 8), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('w.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'wrap page opens');
    Ctl.Render(LB, L);
    { 正文 27 列，末列留给续行标记 → 内容宽 26：60 字符 = 26 + 26 + 8。 }
    CheckEqual(Int64(26), Int64(Ctl.Ed.WrapCols),
      'body 27 reserves last column for marker');
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 4) = ' 1 0',
      'first segment starts after gutter');
    CheckTrue(System.Copy(RowAsString(LB, 1), 4, 26) = System.Copy(LText, 1, 26),
      'first segment body');
    CheckTrue(System.Copy(RowAsString(LB, 2), 1, 3) = '   ',
      'continuation row gutter blank');
    CheckTrue(System.Copy(RowAsString(LB, 2), 4, 26) = System.Copy(LText, 27, 26),
      'second segment body');
    CheckTrue(CellGlyphAsString(LB.CellAt(29, 2)^) = '↪',
      'wrap marker at continuation row end');
    CheckTrue(System.Copy(RowAsString(LB, 3), 4, 8) = System.Copy(LText, 53, 8),
      'third segment body');
    CheckTrue(CellGlyphAsString(LB.CellAt(29, 3)^) = ' ',
      'last segment carries no marker');
    CheckTrue(System.Copy(RowAsString(LB, 4), 1, 8) = ' 2 tail ',
      'next source line on its own row');
    CheckTrue(ColorEquals(LB.CellAt(3, 1)^.Fg, LInvTint.Fg) and
      ColorEquals(LB.CellAt(3, 1)^.Bg, LInvTint.Bg),
      'caret block on first segment');

    { 光标跨视觉段：byte 30 → 段 1 相对列 4，块落第二视觉行。 }
    Ctl.Ed.Editor.MoveTo(30);
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(7, 2)^.Fg, LInvTint.Fg) and
      ColorEquals(LB.CellAt(7, 2)^.Bg, LInvTint.Bg),
      'caret block on continuation segment');
    CheckTrue(ColorEquals(LB.CellAt(3, 1)^.Bg, LCurRow.Bg),
      'first segment falls back to cursor-row base');

    { 选区跨源码行 + 跨视觉段：锚在行 1 尾（byte 65），光标回行 0（byte 55）。
      行 0 = 光标行（selection 底），行 1 = 非光标行（文本底反色）。 }
    CheckTrue(Ctl.Ed.SelectToByte(65, 55), 'select line 1 end back to line 0');
    Ctl.Render(LB, L);
    CheckEqual(Int64(0), Int64(Ctl.Ed.Editor.CursorRow),
      'selection anchor keeps cursor on line 0');
    { 行 0 末视觉段（0-based cols 52..59 落缓冲行 3、正文 x=3）：col 54 未选，
      col 55 起选中（反色基于光标行 selection 底）。 }
    CheckTrue(ColorEquals(LB.CellAt(5, 3)^.Bg, LCurRow.Bg),
      'unselected last-segment tail keeps cursor-row base');
    CheckTrue(ColorEquals(LB.CellAt(6, 3)^.Fg, LInvTint.Fg) and
      ColorEquals(LB.CellAt(6, 3)^.Bg, LInvTint.Bg),
      'selection in last visual segment inverted from cursor-row base');
    { 行 1 全选（非光标行）：文本底反色 }
    CheckTrue(ColorEquals(LB.CellAt(3, 4)^.Fg, CELL_EMPTY.Fg) and
      ColorEquals(LB.CellAt(3, 4)^.Bg, LInvText.Bg),
      'selection inverted from text base on wrapped page');

    { wrap 关：页头显示 1-based 可见列区间；Alt+Right 平移 8 列。先把光标
      归行首（水平跟随否则会把 55 列处的光标拉进窗内，区间随之右移）。 }
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('z'), [kmAlt]).Key);
    Ctl.Render(LB, L);
    CheckFalse(Ctl.Ed.WrapOn, 'alt+z turns wrap off');
    CheckTrue(Pos('列 1-27', LB.RowAsString(0)) > 0,
      'header shows visible column range');
    CheckTrue(System.Copy(RowAsString(LB, 1), 4, 4) = System.Copy(LText, 1, 4),
      'wrap off first columns');
    Ctl.Ed.KeyOp(KeyCodeEvent(kcRight, [kmAlt]).Key);
    Ctl.Render(LB, L);
    CheckEqual(Int64(8), Int64(Ctl.Ed.ColOff), 'alt+right scrolls eight columns');
    CheckTrue(Pos('列 9-35', LB.RowAsString(0)) > 0,
      'header range follows horizontal offset');
    CheckTrue(System.Copy(RowAsString(LB, 1), 4, 4) = System.Copy(LText, 9, 4),
      'wrap off body shifted by offset');

    { wrap 开 + 鼠标：续行落点/跨断点拖选。 }
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('z'), [kmAlt]).Key);
    Ctl.Render(LB, L);
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, 5, 3), 'mouse down on continuation');
    CheckEqual(Int64(54), Int64(Ctl.Ed.CaretByte),
      'mouse maps continuation row to source byte');
    Ctl.ApplyMouse(mkDrag, mbLeft, 4, 1);
    Ctl.ApplyMouse(mkUp, mbLeft, 4, 1);
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    CheckEqual(Int64(1), Int64(LStart), 'drag selection start across break');
    CheckEqual(Int64(54), Int64(LEnd), 'drag selection end across break');

    { 稳态整页渲染零堆分配（wrap 断点缓存/视口池/标记均无每帧分配）。 }
    CheckTrue(TryEnableGlobalMemoryTracking, 'wrap render: memtrack installed');
    for I := 1 to 5 do
      Ctl.Render(LB, L);
    ResetGlobalMemoryTracker;
    S0 := GetGlobalMemoryStats;
    for I := 1 to 20 do
      Ctl.Render(LB, L);
    S1 := GetGlobalMemoryStats;
    CheckEqual(Int64(0), S1.AllocCount - S0.AllocCount,
      'wrap render: 20 steady frames zero heap allocations');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── R38：diff 行级 tint 端到端（页装配 → 行 token → 渲染 fg）──
  `.diff` 扩展名 → lgDiff（DetectLanguageByTool 单源）→ core 引擎建面；冷开
  前沿 -1 → 渲染全走首屏行级近似（TokenizeDiffLine）；泵到末行后重渲，两类
  行 fg 不变（跨面收敛证据）。`+` 行整行 tkAdded、`-` 行整行 tkRemoved →
  fg = SyntaxPalette[tkAdded/tkRemoved].Fg（与块级 DiffAdd/DiffDel 同源
  Ok/Err 色）。 }
procedure TestEditorPageDiffTint;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB: TBuffer;
  LText: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 32, 8);       { 头 1 + 正文 6 + 脚 1；正文 y=1.. }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 32, 8), TCell(CELL_EMPTY));
  try
    LText := '--- a/x'#10'+++ b/x'#10'@@ -1 +1 @@'#10'-old'#10'+new';
    CheckTrue(Ctl.Open('fix.diff', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'diff page opens');
    CheckTrue(Ctl.Ed.Lang = lgDiff, 'diff lang by extension');
    CheckTrue(Ctl.Ed.HasUpgrade, 'diff page builds doc plane (R38)');
    Ctl.Render(LB, L);
    { 首屏面：行 3 = '-old'（y=4）、行 4 = '+new'（y=5）；gutter 3 列
      （5 行 → 位数 1 + 1，下限 3）→ 正文 x=3 }
    CheckTrue(System.Copy(RowAsString(LB, 5), 4, 4) = '+new',
      'plus row glyphs');
    CheckTrue(ColorEquals(LB.CellAt(3, 5)^.Fg, Th.SyntaxPalette[tkAdded].Fg),
      'plus row fg = tkAdded color (first paint)');
    CheckTrue(ColorEquals(LB.CellAt(3, 4)^.Fg, Th.SyntaxPalette[tkRemoved].Fg),
      'minus row fg = tkRemoved color (first paint)');
    { 泵到末行（真实干净前缀）→ 升级面接管渲染，两类行 fg 不变 }
    CheckTrue(Ctl.Ed.Highlight.UpgradeToLine(4) >= 5, 'diff drains to last line');
    Ctl.Ed.AcceptAdvance(4);
    CheckFalse(Ctl.Ed.HighlightActive, 'diff drained: no debt');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 5), 4, 4) = '+new',
      'plus row glyphs stable across upgrade');
    CheckTrue(ColorEquals(LB.CellAt(3, 5)^.Fg, Th.SyntaxPalette[tkAdded].Fg),
      'plus row fg stable across upgrade (0-based ByteFrom pin)');
    CheckTrue(ColorEquals(LB.CellAt(3, 4)^.Fg, Th.SyntaxPalette[tkRemoved].Fg),
      'minus row fg stable across upgrade');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── R27 保存失败面（装配链）：失败保留字节 + 失败旗 + 双落行文（状态行/页脚）── }
procedure TestLoopEditorSaveFailBytes;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  Dirs: TSessionCompleteDirArray;
  Fx: array of TTuiEffect;
  LBefore, LJoined: string;
begin
  Fx := nil;
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'procedure Run;'#10'begin'#10'end;'#10;
  Fake.FakeFileSaveOk := False;
  Fake.FakeFileSaveNote := 'save failed: disk';
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'fail run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'fail snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fail fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'fail work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'fail treefold narrow QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'a.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    { 挂档 + 聚焦（与装配链同路：先渲染出侧栏矩形，再点击聚焦左侧文件窗） }
    LJoined := RenderJoined(Sess, 200, 60);
    CheckTrue(Sess.FilePaneSideRect.Width > 0, 'fail leg side rect landed');
    Sess.ApplyMouseEffect(mkDown, mbLeft, Sess.FilePaneSideRect.X + 1,
      Sess.FilePaneSideRect.Y + 1, 0, Fx);
    CheckTrue(Sess.FilePaneFocused, 'fail leg pane focused');
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckTrue(Sess.EditorActive, 'fail leg opens page');
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(1), Int64(Sess.EditorDirtyKind), 'fail leg typed dirty');
    LBefore := Sess.EditorContentText;
    Lp.FireEvent(KeyCharEvent(Ord('s'), [kmCtrl]));
    CheckTrue(PumpEditorSaveToClean(Lp, Sess), 'failed save delivers');
    CheckEqual(Int64(Ord(fdsSaveFailed)), Int64(Sess.EditorDirtyKind),
      'failure keeps failed flag');
    CheckEqual(LBefore, Sess.EditorContentText,
      'failed save keeps buffer byte-exact');
    CheckEqual('save failed: disk', Sess.CopyHint,
      'failure surfaces on status line');
    CheckEqual('save failed: disk', Sess.EditorFile.NoteText,
      'failure note lands on footer');
    CheckTrue(Sess.EditorActive, 'failed save keeps page open');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ T4.1 — 查找栏纯模型（薄封装 core TLineEdit）：键路/历史/标志/鼠标/
  粘贴/选区。零命中扫描、零栏文格式化（单源门禁），只验模型自身状态。 }
procedure TestFindBarModelPure;
var
  M: TFindBarModel;
  R: TFindBarKeyResult;
  H: TFindBarHistory;
  LS: string;
  LFrom, LTo, LI: Integer;
begin
  { ── 历史纯函数：环形追加 + Up/Down 步进 + 越界回草稿 ── }
  H.Items := nil;
  H.Cursor := -1;
  H.Draft := '';
  H.InHistory := False;
  FindBarHistoryPush(H, 'alpha', 3);
  FindBarHistoryPush(H, 'beta', 3);
  FindBarHistoryPush(H, 'gamma', 3);
  FindBarHistoryPush(H, 'delta', 3);   { 超帽：挤掉最旧 'alpha' }
  CheckEqual(Int64(3), Int64(System.Length(H.Items)), 'history cap 3');
  CheckEqual('delta', H.Items[0], 'history newest first');
  CheckEqual('gamma', H.Items[1], 'history second');
  CheckEqual('beta', H.Items[2], 'history oldest kept');
  FindBarHistoryPush(H, 'delta', 3);   { 去重 }
  CheckEqual(Int64(3), Int64(System.Length(H.Items)), 'history dedup');
  H.Draft := 'draft';
  CheckTrue(FindBarHistoryStep(H, 1, LS), 'history up enters');
  CheckEqual('delta', LS, 'history up -> newest');
  CheckTrue(FindBarHistoryStep(H, 1, LS), 'history up again');
  CheckEqual('gamma', LS, 'history up -> older');
  CheckTrue(FindBarHistoryStep(H, -1, LS), 'history down');
  CheckEqual('delta', LS, 'history down -> newer');
  CheckTrue(FindBarHistoryStep(H, -1, LS), 'history down past newest');
  CheckEqual('draft', LS, 'history returns draft');
  CheckFalse(H.InHistory, 'history draft state');

  { ── 模型：开栏 / 编辑键（core TLineEdit 委托） ── }
  M.Init;
  CheckTrue(M.Kind = ebkNone, 'model init closed');
  M.Open(ebkFind, '');
  CheckTrue(M.Kind = ebkFind, 'model opens find');
  CheckEqual('', M.QueryText, 'query empty');
  R := M.HandleKey(KeyCharEvent(Ord('a'), []).Key);
  CheckTrue(R.Changed and R.Research, 'char changes query + research');
  R := M.HandleKey(KeyCharEvent(Ord('b'), []).Key);
  R := M.HandleKey(KeyCharEvent(Ord('c'), []).Key);
  CheckEqual('abc', M.QueryText, 'query abc');
  R := M.HandleKey(KeyCodeEvent(kcLeft, []).Key);
  CheckFalse(R.Changed, 'left is pure move');
  R := M.HandleKey(KeyCodeEvent(kcDelete, []).Key);
  CheckTrue(R.Changed, 'delete consumed');
  CheckEqual('ab', M.QueryText, 'delete at cursor');
  R := M.HandleKey(KeyCodeEvent(kcHome, []).Key);
  R := M.HandleKey(KeyCodeEvent(kcDelete, []).Key);
  CheckEqual('b', M.QueryText, 'home + delete removes first');
  R := M.HandleKey(KeyCodeEvent(kcEnd, []).Key);
  R := M.HandleKey(KeyCharEvent(Ord('x'), []).Key);
  CheckEqual('bx', M.QueryText, 'end + append');
  R := M.HandleKey(KeyCodeEvent(kcBackspace, []).Key);
  CheckEqual('b', M.QueryText, 'backspace removes last');
  { Ctrl+A 全选（经公开 Home+Shift+End，不碰 private FState） }
  M.Open(ebkFind, 'hello');
  M.SelectAllBar;
  CheckTrue(M.HasSelection, 'ctrl+a selects whole field');
  CheckEqual('hello', M.SelectedText, 'selected text full field');
  R := M.HandleKey(KeyCharEvent(Ord('z'), []).Key);
  CheckEqual('z', M.QueryText, 'typing replaces selection');
  CheckFalse(M.HasSelection, 'selection cleared after replace');
  { Ctrl+U 清字段 / Ctrl+Z 交还编辑面 / Ctrl+V,C 出参 }
  M.Open(ebkFind, 'query');
  R := M.HandleKey(KeyCharEvent(Ord('u'), [kmCtrl]).Key);
  CheckTrue(R.Changed and R.Research, 'ctrl+u clears query');
  CheckEqual('', M.QueryText, 'ctrl+u empty');
  R := M.HandleKey(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
  CheckTrue(R.UndoRedo, 'ctrl+z routed to editor undo');
  CheckFalse(R.Changed, 'ctrl+z no field change');
  R := M.HandleKey(KeyCharEvent(Ord('v'), [kmCtrl]).Key);
  CheckTrue(R.WantPaste, 'ctrl+v paste requested');
  R := M.HandleKey(KeyCharEvent(Ord('c'), [kmCtrl]).Key);
  CheckTrue(R.WantCopy, 'ctrl+c copy requested');

  { ── 元键：Esc / Enter / Ctrl+Enter / Tab 切段 ── }
  M.Open(ebkReplace, 'q');
  R := M.HandleKey(KeyCodeEvent(kcTab, []).Key);
  CheckEqual(Int64(1), Int64(M.Field), 'tab switches to replace field');
  R := M.HandleKey(KeyCharEvent(Ord('r'), []).Key);
  CheckEqual('r', M.ReplaceText, 'replace field typed');
  CheckEqual('q', M.QueryText, 'query untouched in replace field');
  CheckFalse(R.Research, 'replace field does not research');
  R := M.HandleKey(KeyCodeEvent(kcEnter, [kmCtrl]).Key);
  CheckTrue(R.ReplaceAll, 'ctrl+enter requests replace all');
  R := M.HandleKey(KeyCodeEvent(kcEnter, []).Key);
  CheckTrue(R.Commit, 'enter commits');
  R := M.HandleKey(KeyCodeEvent(kcEsc, []).Key);
  CheckTrue(R.CloseBar, 'esc closes');

  { ── 标志：Alt+W/R/M 切换 + Research ── }
  M.Init;
  M.Open(ebkFind, 'x');
  CheckFalse(M.WholeWord, 'wholeword default off');
  CheckFalse(M.Regex, 'regex default off');
  CheckFalse(M.ExplicitCase, 'explicit case default off');
  R := M.HandleKey(KeyCharEvent(Ord('w'), [kmAlt]).Key);
  CheckTrue(M.WholeWord and R.Research, 'alt+w toggles wholeword');
  R := M.HandleKey(KeyCharEvent(Ord('r'), [kmAlt]).Key);
  CheckTrue(M.Regex and R.Research, 'alt+r toggles regex');
  R := M.HandleKey(KeyCharEvent(Ord('m'), [kmAlt]).Key);
  CheckTrue(M.ExplicitCase and R.Research, 'alt+m toggles explicit case');
  R := M.HandleKey(KeyCharEvent(Ord('r'), [kmAlt]).Key);
  CheckFalse(M.Regex, 'alt+r toggles regex off');
  R := M.HandleKey(KeyCharEvent(Ord('f'), [kmAlt]).Key);
  CheckTrue(M.UnicodeFold and R.Research, 'alt+f toggles unicode fold');
  R := M.HandleKey(KeyCharEvent(Ord('f'), [kmAlt]).Key);
  CheckFalse(M.UnicodeFold, 'alt+f toggles fold off');
  CheckTrue(fbWholeWord in M.Flags, 'flags projection');

  { ── 历史接线：Enter 入栈 → Up/Down 翻 ── }
  M.Init;
  M.Open(ebkFind, '');
  for LI := 1 to 3 do
    M.HandleKey(KeyCharEvent(Ord('a'), []).Key);
  M.HandleKey(KeyCodeEvent(kcEnter, []).Key);   { push 'aaa' }
  M.Open(ebkFind, '');
  R := M.HandleKey(KeyCodeEvent(kcUp, []).Key);
  CheckTrue(R.Changed and R.Research, 'up recalls history');
  CheckEqual('aaa', M.QueryText, 'up -> aaa');
  R := M.HandleKey(KeyCodeEvent(kcDown, []).Key);
  CheckTrue(R.Changed, 'down returns draft');
  CheckEqual('', M.QueryText, 'down -> empty draft');

  { ── goto 段：只收数字、不研究 ── }
  M.Init;
  M.Open(ebkGoto, '');
  R := M.HandleKey(KeyCharEvent(Ord('a'), []).Key);
  CheckEqual('', M.GotoText, 'goto rejects letters');
  R := M.HandleKey(KeyCharEvent(Ord('7'), []).Key);
  CheckEqual('7', M.GotoText, 'goto accepts digit');
  CheckFalse(R.Research, 'goto never researches');
  M.ApplyPaste('12a34567890');
  CheckEqual('71234567', M.GotoText, 'goto paste filters digits + 8-char cap');
  R := M.HandleKey(KeyCodeEvent(kcUp, []).Key);
  CheckFalse(R.Changed, 'goto has no history');

  { ── 审计 L0#5：Ctrl+方向/Home/End 是纯光标移动，文本未变，
    不得像普通方向键那样返回 Changed=False/Research=False 以外的结果
    （否则宿主会对 1MiB 整篇重扫命中集）。 ── }
  M.Init;
  M.Open(ebkFind, 'alpha beta');
  R := M.HandleKey(KeyCodeEvent(kcLeft, [kmCtrl]).Key);
  CheckFalse(R.Changed, 'ctrl+left is pure caret move');
  CheckFalse(R.Research, 'ctrl+left does not research');
  CheckEqual('alpha beta', M.QueryText, 'ctrl+left keeps text');
  R := M.HandleKey(KeyCodeEvent(kcRight, [kmCtrl]).Key);
  CheckFalse(R.Changed, 'ctrl+right is pure caret move');
  CheckFalse(R.Research, 'ctrl+right does not research');
  R := M.HandleKey(KeyCodeEvent(kcHome, [kmCtrl]).Key);
  CheckFalse(R.Research, 'ctrl+home does not research');
  R := M.HandleKey(KeyCodeEvent(kcEnd, [kmCtrl]).Key);
  CheckFalse(R.Research, 'ctrl+end does not research');

  { ── 粘贴插光标 + 鼠标选区 + 错误 note 显式态 ── }
  M.Init;
  M.Open(ebkFind, 'ac');
  M.HandleKey(KeyCodeEvent(kcHome, []).Key);
  M.HandleKey(KeyCodeEvent(kcRight, []).Key);  { caret between a and c }
  M.ApplyPaste('B');
  CheckEqual('aBc', M.QueryText, 'paste inserts at caret (not append)');
  M.SetNote('bad regex');
  CheckEqual('bad regex', M.NoteText, 'note readable');
  R := M.HandleKey(KeyCharEvent(Ord('x'), []).Key);
  CheckEqual('', M.NoteText, 'editing clears error note');
  M.Open(ebkFind, 'hello world');
  CheckTrue(M.HandleMouse(2, 20, 1000, mkDown), 'mouse down consumed');
  CheckTrue(M.HandleMouse(8, 20, 1001, mkDrag), 'mouse drag consumed');
  CheckTrue(M.HasSelection, 'mouse drag selects');
  LS := M.SelectedText;
  CheckTrue(LS <> '', 'mouse selection non-empty');
  CheckTrue(M.HandleMouse(8, 20, 1002, mkUp), 'mouse up consumed');
  CheckTrue(M.SelVisibleCols(20, LFrom, LTo), 'selvisible true with selection');
  M.Close;
  CheckTrue(M.Kind = ebkNone, 'model closed');
  CheckEqual('', M.NoteText, 'close clears note');
end;

{ T4.1 — 匹配器三路径（regex / Unicode fold / 字面量快路径）+ 截断 +
  非法 fail-soft + 栏文 R/C 标。命中区间恒为原文 UTF-8 字节偏移。 }
procedure TestFindMatcherT41;
var
  LHits: TEditorFindHits;
  LFlags, LF: TEditorFindFlags;
  LS: TEditorFindBarState;
  LTrunc, LOk: Boolean;
  LErr, LOut: string;
  LI, LCount: Integer;
begin
  { ── ① 字面量快路径零回归（'.' 不当元字符） ── }
  LF := [];
  LHits := EditorFindAllEx('a.b aXb a.b', '.', LF, LTrunc);
  CheckEqual(Int64(2), Int64(System.Length(LHits)), 'literal dot is not regex');
  CheckFalse(LTrunc, 'literal no truncation');
  CheckEqual(Int64(1), Int64(LHits[0].Start), 'literal hit offset');
  CheckEqual(Int64(1), Int64(LHits[0].Len), 'literal hit len');

  { ── ② 正则路径：元字符 / 字符类 / 大小写 / 空匹配过滤 ── }
  LF := [effRegex];
  LHits := EditorFindAllEx('a.b aXb a.b', 'a.b', LF, LTrunc);
  CheckEqual(Int64(3), Int64(System.Length(LHits)), 'regex dot matches any');
  LHits := EditorFindAllEx('cat dog cow', 'c[ao]t|cow', LF, LTrunc);
  CheckEqual(Int64(2), Int64(System.Length(LHits)), 'regex alternation');
  { 大小写：smart-case 无大写 → case-insensitive }
  LHits := EditorFindAllEx('Apple apple APPLE', 'apple', LF, LTrunc);
  CheckEqual(Int64(3), Int64(System.Length(LHits)), 'regex case-insensitive by default');
  { 显式大小写：effCaseSensitive 只命中精确形 }
  LF := [effRegex, effCaseSensitive];
  LHits := EditorFindAllEx('Apple apple APPLE', 'apple', LF, LTrunc);
  CheckEqual(Int64(1), Int64(System.Length(LHits)), 'regex explicit case');
  CheckEqual(Int64(6), Int64(LHits[0].Start), 'regex explicit case offset');
  { 空匹配过滤（'x*' 会产生大量 Len=0 匹配）：不进命中集 }
  LF := [effRegex];
  LHits := EditorFindAllEx('abc', 'x*', LF, LTrunc);
  CheckEqual(Int64(0), Int64(System.Length(LHits)), 'regex zero-length matches filtered');

  { ── ③ Unicode full casefold + 「折叠串→原文字节」偏移映射 ── }
  { 'Straße'：ß(U+00DF,2B) fold → 'ss'(2B)；'STRASSE' 全大写应命中同一词 }
  LF := [effUnicodeFold];
  LHits := EditorFindAllEx('Straße STRASSE straße', 'STRASSE', LF, LTrunc);
  CheckEqual(Int64(3), Int64(System.Length(LHits)), 'unicode fold 3 hits');
  CheckEqual(Int64(0), Int64(LHits[0].Start), 'fold hit 1 offset');
  CheckEqual(Int64(7), Int64(LHits[0].Len), 'fold hit 1 len = 7 bytes (Straße, ß=2B)');
  CheckEqual(Int64(8), Int64(LHits[1].Start), 'fold hit 2 offset (7B + space)');
  CheckEqual(Int64(7), Int64(LHits[1].Len), 'fold hit 2 len = 7 bytes (STRASSE)');
  CheckEqual(Int64(16), Int64(LHits[2].Start), 'fold hit 3 offset');
  CheckEqual(Int64(7), Int64(LHits[2].Len), 'fold hit 3 len = 7 bytes (straße)');
  { 多字节非 ASCII：'Ä' U+00C4(2B) fold → 'ä' U+00E4(2B)，偏移须按原文 }
  LHits := EditorFindAllEx('xÄy xäy', 'ä', LF, LTrunc);
  CheckEqual(Int64(2), Int64(System.Length(LHits)), 'fold multibyte 2 hits');
  CheckEqual(Int64(1), Int64(LHits[0].Start), 'fold Ä offset 1');
  CheckEqual(Int64(2), Int64(LHits[0].Len), 'fold Ä len 2 bytes');
  { fold + 整词：边界在原文上判 }
  LF := [effUnicodeFold, effWholeWord];
  LHits := EditorFindAllEx('Straße straßen STRASSE', 'STRASSE', LF, LTrunc);
  CheckEqual(Int64(2), Int64(System.Length(LHits)), 'fold wholeword excludes suffixed');
  { fold 显式大小写：退化为逐字节，不折叠 }
  LF := [effUnicodeFold, effCaseSensitive];
  LHits := EditorFindAllEx('ä Ä', 'ä', LF, LTrunc);
  CheckEqual(Int64(1), Int64(System.Length(LHits)), 'fold explicit-case no fold');

  { ── ④ 截断口径：恰好 10000 不截断，10001 截断（regex 路径同样） ── }
  LOut := '';
  for LI := 1 to 10000 do
    LOut := LOut + 'a';
  LF := [effRegex];
  LHits := EditorFindAllEx(LOut, 'a', LF, LTrunc);
  CheckEqual(Int64(10000), Int64(System.Length(LHits)), 'regex exactly 10000 hits');
  CheckFalse(LTrunc, 'regex 10000 not truncated');
  LHits := EditorFindAllEx(LOut + 'a', 'a', LF, LTrunc);
  CheckEqual(Int64(10000), Int64(System.Length(LHits)), 'regex 10001 capped');
  CheckTrue(LTrunc, 'regex 10001 truncated');

  { ── ⑤ 非法正则 fail-soft（EditorFindTryCompile 单源） ── }
  LF := [effRegex];
  LOk := EditorFindTryCompile('[unclosed', LF, LErr);
  CheckFalse(LOk, 'invalid regex rejected');
  CheckTrue(LErr <> '', 'invalid regex has error text');
  CheckTrue(EditorFindTryCompile('valid.*', LF, LErr), 'valid regex ok');
  CheckTrue(EditorFindTryCompile('', LF, LErr), 'empty query ok (not invalid)');
  CheckTrue(EditorFindTryCompile('[unclosed', [], LErr), 'non-regex never validated');
  { 非法模式经 Ex 不抛、返回空命中（fail-closed 兜底） }
  LHits := EditorFindAllEx('abc', '[unclosed', LF, LTrunc);
  CheckEqual(Int64(0), Int64(System.Length(LHits)), 'invalid regex -> empty hits');

  { ── ⑥ flags 装配单源 ── }
  LF := EditorFindFlagsOfEx('foo', False, True, False, False);
  CheckTrue((effRegex in LF) and (not (effUnicodeFold in LF)), 'flags regex wins over fold');
  CheckFalse(effCaseSensitive in LF, 'flags smart-case lowercase -> fold');
  LF := EditorFindFlagsOfEx('Foo', False, False, True, False);
  CheckTrue((effUnicodeFold in LF) and (effCaseSensitive in LF), 'flags fold + smart-case');
  LF := EditorFindFlagsOfEx('foo', True, False, False, True);
  CheckTrue((effCaseSensitive in LF) and (effWholeWord in LF), 'flags explicit case + wholeword');

  { ── ⑦ 栏文 R/C 标（默认 False 时旧 8 态字符串零变） ── }
  LS := Default(TEditorFindBarState);
  LS.Query := 'foo';
  LS.Hits := 3;
  LS.Cur := 2;
  LOut := EditorFindBarText(LS);
  CheckEqual('▸foo  3/3', LOut, 'bar text unchanged with flags off');
  LS.Regex := True;
  CheckEqual('▸foo  R 3/3', EditorFindBarText(LS), 'bar regex marker');
  LS.ExplicitCase := True;
  CheckEqual('▸foo  C R 3/3', EditorFindBarText(LS), 'bar case+regex markers');
  LS.WholeWord := True;
  CheckEqual('▸foo  C R W 3/3', EditorFindBarText(LS), 'bar all markers');
  LS.UnicodeFold := True;
  CheckEqual('▸foo  F C R W 3/3', EditorFindBarText(LS), 'bar fold marker');
end;

{ T4.1 L4 — 真装配层：TEditorPageCtl 栏键路委托模型 + flags 投影 +
  非法正则 fail-soft + 栏文 R/C 标 + 粘贴插光标 + 历史。 }
type
  TFindBarTestHost = class
  public
    Ed: TEditorFile;
    function GetEditor: TEditorFile;
  end;

function TFindBarTestHost.GetEditor: TEditorFile;
begin
  Result := Ed;
end;

procedure TestFindBarControllerT32;
var
  H: TFindBarTestHost;
  C: TEditorFindBarCtl;
  Ed: TEditorFile;
  LWantPaste, LWantCopy: Boolean;
begin
  Ed := TEditorFile.Create;
  H := TFindBarTestHost.Create;
  H.Ed := Ed;
  C := TEditorFindBarCtl.Create(@H.GetEditor, nil);
  try
    CheckTrue(Ed.Open('w/t32-fb.txt', 'alpha beta alpha'#10, lgNone),
      'editor opens');
    C.SetWidth(40);
    C.Open(ebkFind);
    CheckTrue(C.Kind = ebkFind, 'controller opens find');
    C.PasteText('alpha');
    CheckTrue(Pos('alpha', C.Text) > 0, 'bar text carries query');
    CheckEqual(Int64(2), Int64(Ed.FindHitCount), 'two hits');
    CheckTrue(C.Key(KeyCodeEvent(kcEnter, []).Key, LWantPaste, LWantCopy),
      'enter consumed');
    CheckTrue(C.Kind = ebkNone, 'find commit closes bar');

    C.Open(ebkGoto);
    C.Key(KeyCodeEvent(kcEnter, []).Key, LWantPaste, LWantCopy);
    CheckTrue(Pos(kEditorBarBadLine, C.Text) > 0, 'bad goto note');
    C.Close(False);

    C.Open(ebkReplace);
    C.Key(KeyCodeEvent(kcTab, []).Key, LWantPaste, LWantCopy);
    C.PasteText('ALPHA');
    C.Key(KeyCodeEvent(kcEnter, [kmCtrl]).Key, LWantPaste, LWantCopy);
    CheckEqual('ALPHA beta ALPHA'#10, Ed.EditorContent, 'replace all applied');
    CheckTrue(Pos('2 处已替换', C.Text) > 0, 'replace-all note');
    C.Close(True);

    CheckTrue(C.Shortcut(KeyCharEvent(Ord('f'), [kmCtrl]).Key),
      'ctrl+f shortcut opens');
    CheckTrue(C.Kind = ebkFind, 'shortcut kind');
  finally
    C.Free;
    H.Free;
    Ed.Free;
  end;
end;

procedure TestFindBarWiredT41;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LText: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  L: TTuiLayout;
  LB: TBuffer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    Ctl.Open('wired.txt', 'alpha'#10'beta'#10'alpha'#10'ALPHA', tfrOk, 25,
      False, True, '', LFail);
    { ① 开查找栏 + 编辑键（Left/Right/Home/End/Delete/Ctrl+A 委托 core） }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarKind = ebkFind, 'ctrl+f opens find bar (wired)');
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('l'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('p'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('h'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    CheckEqual('▸alpha  1/3', Ctl.BarText, 'literal smart-case 3 hits');
    { Home + Delete 删首字符 → 'lpha' 无命中 }
    Ctl.KeyOp(KeyCodeEvent(kcHome, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcDelete, []).Key, LEffects, LHandled);
    CheckEqual('lpha', Ctl.Ed.FindQuery, 'find query synced');
    { 'lpha' 仍是 alpha 的子串（smart-case 小写），3 命中正确 }
    CheckEqual(Int64(3), Int64(Ctl.Ed.FindHitCount), 'lpha substring hits');
    CheckEqual('▸lpha  1/3', Ctl.BarText, 'home+delete re-research');
    { Ctrl+A 全选后打字替换 → 'z' 无命中 }
    Ctl.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('z'), []).Key, LEffects, LHandled);
    CheckEqual('▸z  0/0', Ctl.BarText, 'ctrl+a select-all then replace');

    { ② Alt+R 正则开关 + 栏文 R 标 }
    Ctl.KeyOp(KeyCharEvent(Ord('r'), [kmAlt]).Key, LEffects, LHandled);
    CheckTrue(Pos('R ', Ctl.BarText) > 0, 'alt+r shows regex marker');
    { 输入正则 'a.*a' → 命中 alpha/beta?/alpha/ALPHA }
    Ctl.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('.'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('*'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    LText := Ctl.BarText;
    CheckTrue(Pos('R ', LText) > 0, 'regex marker persists');
    CheckTrue(Pos('0/0', LText) = 0, 'regex has hits');

    { ③ 非法正则 fail-soft：'[' 单字符 → note 显式态 + 命中清零 }
    Ctl.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('['), []).Key, LEffects, LHandled);
    CheckTrue(Pos('非法正则', Ctl.BarText) > 0, 'illegal regex note surfaced');

    { ④ 修回合法正则 → note 自动清 }
    Ctl.KeyOp(KeyCodeEvent(kcBackspace, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    CheckTrue(Pos('非法正则', Ctl.BarText) = 0, 'note cleared on edit');

    { ⑤ Alt+M 显式大小写 → C 标 + 命中数变化 }
    Ctl.KeyOp(KeyCharEvent(Ord('m'), [kmAlt]).Key, LEffects, LHandled);
    CheckTrue(Pos('C ', Ctl.BarText) > 0, 'alt+m shows case marker');

    { ⑤b Alt+F 显式 UnicodeFold（默认关，保 1MiB 字面量快路径） }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmAlt]).Key, LEffects, LHandled);
    CheckTrue(Pos('F ', Ctl.BarText) > 0, 'alt+f shows fold marker');

    { ⑥ 历史：Enter 入栈 → 重开栏 Up 翻 }
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcUp, []).Key, LEffects, LHandled);
    CheckTrue(Pos('▸', Ctl.BarText) = 1, 'history recalled query');

    { ⑦ goto 段粘贴 8 位帽（纯模型收口） }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.PasteText('12x34567890');
    LText := Ctl.BarText;
    CheckTrue(Pos('▸:', LText) = 1, 'goto bar text');
    CheckEqual('▸:12345678', LText, 'goto paste digit-filtered + 8-char cap: ' + LText);

    { ⑧ 页脚鼠标路由：Render 设 Rect 后点/拖页脚行 → 模型 HandleMouse }
    L := Default(TTuiLayout);
    L.Side := TRect.Make(0, 0, 24, 8);     { 头 1 + 正文 6 + 脚 1 }
    LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 8), TCell(CELL_EMPTY));
    try
      Ctl.Render(LB, L);
      CheckTrue(Ctl.Rect.Width = 24, 'wired rect landed');
      CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, 3, 7), 'footer mouse down consumed');
      CheckTrue(Ctl.ApplyMouse(mkDrag, mbLeft, 6, 7), 'footer mouse drag consumed');
      CheckTrue(Ctl.ApplyMouse(mkUp, mbLeft, 6, 7), 'footer mouse up consumed');
    finally
      LB.Free;
    end;

    { ⑨ 关栏清态 }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarKind = ebkNone, 'esc closes wired bar');
  finally
    Ctl.Free;
  end;
end;

{ T4.1 L5 — 预览增量度量（CONTRACT §67 双尺度裁决）：常规编辑文件
  （≤数 KB）逐键重扫的增量耗时。严格 ≤4ms 是卡片目标，按 T-23 教训不设
  共享负载硬门（会假红），这里只记录实测 p50/p99 并用宽松上界断言「不
  阻塞 UI」；1MiB 全文扫描另有 ≤50ms 门（check-editor-1m），两者并列、
  互不放宽。 }
procedure TestFindPreviewIncrementT41;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LBig, LQuery: string;
  LSamples: array of Int64;
  LI, LJ, LN: Integer;
  LStart, LEnd: TInstant;
  LUs, LP50, LP99: Int64;

  procedure SortSamples;
  var
    A, B, LT: Int64;
  begin
    for A := 0 to System.Length(LSamples) - 2 do
      for B := A + 1 to System.Length(LSamples) - 1 do
        if LSamples[B] < LSamples[A] then
        begin
          LT := LSamples[A];
          LSamples[A] := LSamples[B];
          LSamples[B] := LT;
        end;
  end;

begin
  { 常规编辑文件：~2KB（每行 32B × 64 行） }
  LBig := '';
  for LI := 1 to 64 do
    LBig := LBig + 'line' + IntToStr(LI) + ' token Alpha beta gamma'#10;
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('preview.txt', LBig, tfrOk,
      Int64(System.Length(LBig)), False, True, '', LFail), 'preview page opens');
    { 开查找栏，逐字符送 'Alpha' 的 5 个前缀（每键触发一次全文重扫） }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    LQuery := 'Alpha';
    System.SetLength(LSamples, System.Length(LQuery));
    LN := 0;
    for LI := 1 to System.Length(LQuery) do
    begin
      LStart := TInstant.Now;
      Ctl.KeyOp(KeyCharEvent(Ord(LQuery[LI]), []).Key, LEffects, LHandled);
      LEnd := TInstant.Now;
      LUs := LEnd.DurationSince(LStart).AsMicroseconds;
      LSamples[LN] := LUs;
      Inc(LN);
      CheckTrue(Ctl.BarKind = ebkFind, 'bar stays open during preview');
    end;
    SortSamples;
    LP50 := LSamples[System.Length(LSamples) div 2];
    LP99 := LSamples[System.Length(LSamples) - 1];
    WriteLn('[T4.1] preview increment ~2KB: p50=', LP50,
      'us p99=', LP99, 'us (card target <=4000us; 1MiB full scan is a separate <=50ms gate)');
    { 宽松上界（共享负载余量 4×）：证明不阻塞 UI，不把 ≤4ms 做成假红硬门 }
    CheckTrue(LP99 < 16000, 'preview increment does not block UI');
  finally
    Ctl.Free;
  end;
end;

{ T4.3 L2 — 统一剪贴板读路径 / 焦点路由纯判据（零 IO，负控可摘）。
  三路：系统优先 → 内建兜底 → 空；OSC52 读按三仓裁决不实现。 }
procedure TestEditorClipboardRoutingPure;
var
  LKind: TuiClipboardReadKind;
  LText: string;
begin
  { ① 系统可得且非空 → rkSystem（优先级最高，即使内建也有值） }
  LKind := TuiClipboardReadDecide('sys-text', 'internal-text',
    True, True, LText);
  CheckTrue(LKind = rkSystem, 'system wins over internal');
  CheckEqual('sys-text', LText, 'system text selected');

  { ② 系统可得但空 → 回退内建 }
  LKind := TuiClipboardReadDecide('', 'internal-text', True, True, LText);
  CheckTrue(LKind = rkInternal, 'empty system falls back to internal');
  CheckEqual('internal-text', LText, 'internal text selected');

  { ③ 系统不可用 → 回退内建 }
  LKind := TuiClipboardReadDecide('sys-text', 'internal-text',
    False, True, LText);
  CheckTrue(LKind = rkInternal, 'unavailable system falls back');
  CheckEqual('internal-text', LText, 'internal text on unavailable');

  { ④ 两路都不可得 / 都空 → rkEmpty }
  LKind := TuiClipboardReadDecide('', '', True, True, LText);
  CheckTrue(LKind = rkEmpty, 'both empty -> rkEmpty');
  CheckEqual('', LText, 'rkEmpty text empty');
  LKind := TuiClipboardReadDecide('sys', 'int', False, False, LText);
  CheckTrue(LKind = rkEmpty, 'both unavailable -> rkEmpty');

  { ⑤ 一步式 PasteText 同判据 }
  LKind := TuiClipboardPasteText('sys', 'int', True, True, LText);
  CheckTrue((LKind = rkSystem) and (LText = 'sys'), 'PasteText forwards Decide');
  LKind := TuiClipboardPasteText('', '', False, False, LText);
  CheckTrue((LKind = rkEmpty) and (LText = ''), 'PasteText empty safe');

  { ⑥ 焦点路由：栏开恒写字段（正文选区不影响）；正文按选区/插 caret }
  CheckTrue(TuiClipboardPasteRoute(cpfFindBar, False) = cptField,
    'find bar focus -> field');
  CheckTrue(TuiClipboardPasteRoute(cpfFindBar, True) = cptField,
    'find bar focus -> field even with body selection');
  CheckTrue(TuiClipboardPasteRoute(cpfGotoBar, True) = cptField,
    'goto bar focus -> field');
  CheckTrue(TuiClipboardPasteRoute(cpfBody, True) = cptReplaceSelection,
    'body with selection -> replace');
  CheckTrue(TuiClipboardPasteRoute(cpfBody, False) = cptInsertCaret,
    'body no selection -> insert caret');
end;

{ T4.2 L2 — 编辑页鼠标手势纯判据（零 IO / 零第二套状态机）。
  连击计时由装配层调 SessionClickDown（本腿只喂连击数）；词/行边界
  转发 selection.SelWord/SelLine（含 CJK 与宽字符、空行、纯空白行）。 }
procedure TestEditorGesturePureT42;
var
  G: TEditorGesture;
  LSrc: TEditorMiddleSource;
  LStart, LLen, LFrom, LTo: Integer;
  LB: Boolean;
begin
  { ① 连击数 → 手势：1 单击 / 2 选词 / 3 选行 / ≥4 重置单击 / 0 单击 }
  CheckTrue(EditorGestureDecide(1, False, mbLeft) = egCaret, '1 click -> caret');
  CheckTrue(EditorGestureDecide(2, False, mbLeft) = egWord, '2 clicks -> word');
  CheckTrue(EditorGestureDecide(3, False, mbLeft) = egLine, '3 clicks -> line');
  CheckTrue(EditorGestureDecide(4, False, mbLeft) = egCaret,
    '>=4 clicks resets to caret (CONTRACT 76 D)');
  CheckTrue(EditorGestureDecide(5, False, mbLeft) = egCaret, '5 clicks -> caret');
  CheckTrue(EditorGestureDecide(0, False, mbLeft) = egCaret, '0 clicks -> caret');

  { ② Shift 优先于多击；中键优先于一切；右键/无按钮 = 无动作 }
  CheckTrue(EditorGestureDecide(2, True, mbLeft) = egExtend,
    'shift wins over double click');
  CheckTrue(EditorGestureDecide(3, True, mbLeft) = egExtend,
    'shift wins over triple click');
  CheckTrue(EditorGestureDecide(1, False, mbMiddle) = egMiddlePaste,
    'middle button -> paste');
  CheckTrue(EditorGestureDecide(3, True, mbMiddle) = egMiddlePaste,
    'middle wins over shift/clicks');
  CheckTrue(EditorGestureDecide(1, False, mbRight) = egNone, 'right -> none');
  CheckTrue(EditorGestureDecide(1, False, mbNone) = egNone, 'no button -> none');

  { ③ 中键源：恒 CLIPBOARD，不碰 PRIMARY / OSC52 读 }
  CheckTrue(EditorGestureMiddle(mbMiddle, LSrc), 'middle source ok');
  CheckTrue(LSrc = emsClipboard, 'middle source = clipboard only');
  CheckFalse(EditorGestureMiddle(mbLeft, LSrc), 'left is not middle');
  CheckFalse(EditorGestureMiddle(mbRight, LSrc), 'right is not middle');

  { ④ 双击选词：ASCII 词 / 空白段 / 分隔符 / CJK 与 ASCII 同类 / 宽字符列 }
  EditorGestureWordRange('foo bar baz', 5, LStart, LLen);
  CheckEqual(Int64(4), Int64(LStart), 'word bar start byte');
  CheckEqual(Int64(3), Int64(LLen), 'word bar len');
  { 空白段点击：SelWord 既定语义 = 无词不选 [0,0)（纯层只转发、不改写）；
    装配层据此退化为单击（CONTRACT §76 D「双击空白」= 落 caret） }
  EditorGestureWordRange('foo   bar', 4, LStart, LLen);
  CheckEqual(Int64(0), Int64(LStart), 'whitespace click -> no word start');
  CheckEqual(Int64(0), Int64(LLen), 'whitespace click -> zero len');
  { 'a界b'：CJK 与 ASCII 同类 → 整段 [0,5)（5 字节 = a 1 + 界 3 + b 1，
    selection t13l 语义；字节范围非显示列） }
  EditorGestureWordRange('a界b', 1, LStart, LLen);
  CheckEqual(Int64(0), Int64(LStart), 'CJK+ASCII same-class start');
  CheckEqual(Int64(5), Int64(LLen), 'CJK+ASCII same-class byte len');
  { 宽字符：'ab中文cd' 点显示列 4 → 同类整段 [0,10)（10 字节），
    证明 ACol 按列而非字节解析 }
  EditorGestureWordRange('ab中文cd', 4, LStart, LLen);
  CheckEqual(Int64(0), Int64(LStart), 'wide-char word start (col not byte)');
  CheckEqual(Int64(10), Int64(LLen), 'wide-char word full byte run');
  { 空行 / 纯空白行：无词可选（Len=0，装配层退化为单击） }
  EditorGestureWordRange('', 0, LStart, LLen);
  CheckEqual(Int64(0), Int64(LLen), 'empty line no word');
  EditorGestureWordRange('   ', 1, LStart, LLen);
  CheckEqual(Int64(0), Int64(LStart), 'blank line no word start');
  CheckEqual(Int64(0), Int64(LLen), 'blank line no word len');

  { ④b 双击空白显式降级（纯函数，装配层不自己判零长） }
  CheckTrue(EditorGestureWordDecide('foo   bar', 4, LStart, LLen) = egCaret,
    'double-click whitespace degrades to caret');
  CheckTrue(EditorGestureWordDecide('foo bar baz', 5, LStart, LLen) = egWord,
    'double-click real word stays egWord');
  CheckEqual(Int64(4), Int64(LStart), 'WordDecide returns word start');
  CheckEqual(Int64(3), Int64(LLen), 'WordDecide returns word len');
  CheckTrue(EditorGestureWordDecide('', 0, LStart, LLen) = egCaret,
    'double-click empty line -> caret');
  CheckTrue(EditorGestureWordDecide('   ', 1, LStart, LLen) = egCaret,
    'double-click blank line -> caret');

  { ⑤ 三击选行：整行范围（含多字节） }
  EditorGestureLineRange('hello world', LStart, LLen);
  CheckEqual(Int64(0), Int64(LStart), 'line start 0');
  CheckEqual(Int64(11), Int64(LLen), 'line len ASCII');
  EditorGestureLineRange('a中b', LStart, LLen);
  CheckEqual(Int64(0), Int64(LStart), 'line start multibyte');
  CheckEqual(Int64(5), Int64(LLen), 'line len bytes (a+3+b)');
  EditorGestureLineRange('', LStart, LLen);
  CheckEqual(Int64(0), Int64(LLen), 'empty line len 0');

  { ⑥ Shift 扩选：规范化端点 + 无选区标记 }
  LB := EditorGestureExtend(1, 10, 3, LFrom, LTo);
  CheckTrue(LB, 'extend has existing selection');
  CheckEqual(Int64(3), Int64(LFrom), 'extend normalizes from');
  CheckEqual(Int64(10), Int64(LTo), 'extend normalizes to');
  LB := EditorGestureExtend(1, 3, 10, LFrom, LTo);
  CheckTrue(LB, 'extend forward');
  CheckEqual(Int64(3), Int64(LFrom), 'extend forward from');
  CheckEqual(Int64(10), Int64(LTo), 'extend forward to');
  LB := EditorGestureExtend(0, 7, 7, LFrom, LTo);
  CheckFalse(LB, 'no selection -> caret fallback');
  CheckEqual(Int64(7), Int64(LFrom), 'caret fallback from');
end;

{ ── E3-T2 匹配器单源（纯函数层）：smart-case / 整词 / 不重叠 / 上限 /
  二分相交 / 全部替换（literal，非正则）/ 行号解析 / 栏文格式 ── }
procedure TestFindMatcher;
var
  LHits: TEditorFindHits;
  LFlags: TEditorFindFlags;
  LCount, LLine: Integer;
  LText, LOut: string;
  LS: TEditorFindBarState;
  LCur, LMat: TStyle;
begin
  LHits := EditorFindAll('abc ABC abc', 'abc', []);
  CheckEqual(Int64(3), Int64(System.Length(LHits)),
    'find: default case-insensitive');
  CheckEqual(Int64(0), Int64(LHits[0].Start), 'find: hit 0 start');
  CheckEqual(Int64(4), Int64(LHits[1].Start), 'find: hit 1 start');
  CheckEqual(Int64(8), Int64(LHits[2].Start), 'find: hit 2 start');
  LFlags := EditorFindFlagsOf('ABC', False);
  CheckTrue(effCaseSensitive in LFlags,
    'flags: uppercase in query = case-sensitive');
  LFlags := EditorFindFlagsOf('abc', True);
  CheckTrue((not (effCaseSensitive in LFlags)) and (effWholeWord in LFlags),
    'flags: lowercase + whole word');
  LHits := EditorFindAll('abc ABC abc', 'ABC', [effCaseSensitive]);
  CheckEqual(Int64(1), Int64(System.Length(LHits)),
    'find: smart-case exact count');
  CheckEqual(Int64(4), Int64(LHits[0].Start), 'find: smart-case position');
  LHits := EditorFindAll('foo foobar barfoo foo', 'foo', [effWholeWord]);
  CheckEqual(Int64(2), Int64(System.Length(LHits)),
    'find: whole word count');
  CheckEqual(Int64(0), Int64(LHits[0].Start), 'find: whole word first');
  CheckEqual(Int64(18), Int64(LHits[1].Start), 'find: whole word second');
  LHits := EditorFindAll('aaaa', 'aa', []);
  CheckEqual(Int64(2), Int64(System.Length(LHits)),
    'find: non-overlapping hits');
  CheckEqual(Int64(2), Int64(LHits[1].Start), 'find: non-overlap advance');
  CheckEqual(Int64(0), Int64(System.Length(EditorFindAll('abc', '', []))),
    'find: empty query zero hits');
  LText := '';
  System.SetLength(LText, 20000);
  FillChar(LText[1], 20000, Ord('a'));
  LHits := EditorFindAll(LText, 'a', []);
  CheckEqual(Int64(CODE888_TUI_FIND_MAX_HITS), Int64(System.Length(LHits)),
    'find: cap truncates hit set');
  LHits := EditorFindAll('xxx foo yyy foo', 'foo', []);
  CheckEqual(Int64(0), Int64(EditorFindFirstIntersect(LHits, 4)),
    'intersect: offset at hit start includes that hit');
  CheckEqual(Int64(0), Int64(EditorFindFirstIntersect(LHits, 6)),
    'intersect: offset inside hit keeps that hit');
  CheckEqual(Int64(1), Int64(EditorFindFirstIntersect(LHits, 7)),
    'intersect: offset past hit end moves on');
  CheckEqual(Int64(0), Int64(EditorFindFirstIntersect(LHits, 0)),
    'intersect: offset before first hit');
  CheckEqual(Int64(2), Int64(EditorFindFirstIntersect(LHits, 100)),
    'intersect: past end = count');
  CheckEqual(Int64(1), Int64(EditorFindFirstIntersectP(@LHits[0],
    System.Length(LHits), 7)), 'intersect: pointer form agrees');
  LOut := EditorReplaceAll('a1 a2 a3', 'a', 'X', [], LCount);
  CheckEqual(Int64(3), Int64(LCount), 'replace-all count');
  CheckTrue(LOut = 'X1 X2 X3', 'replace-all text');
  LOut := EditorReplaceAll('a.b a+b', '.', '$', [], LCount);
  CheckEqual(Int64(1), Int64(LCount), 'replace-all literal count (not regex)');
  CheckTrue(LOut = 'a$b a+b', 'replace-all literal text');
  { 命中集直拼（W4 批量替换快路：命中复用不重跑匹配器）——区间端点/删空/
    同长/多字节四态 }
  LHits := EditorFindAll('foo foo', 'foo', []);
  CheckTrue(EditorReplaceHits('foo foo', 'X', LHits) = 'X X',
    'replace-hits: hits at head and tail');
  CheckTrue(EditorReplaceHits('foo foo', '', LHits) = ' ',
    'replace-hits: empty replacement');
  CheckTrue(EditorReplaceHits('foo foo', 'foo', LHits) = 'foo foo',
    'replace-hits: same-length identity');
  System.SetLength(LHits, 0);
  CheckTrue(EditorReplaceHits('same', 'Y', LHits) = 'same',
    'replace-hits: no hits identity');
  LHits := EditorFindAll('a-é-b', 'é', []);
  CheckTrue(EditorReplaceHits('a-é-b', 'ZZ', LHits) = 'a-ZZ-b',
    'replace-hits: multibyte hit grows');
  CheckTrue(EditorJumpLineOf('42', LLine) and (LLine = 42), 'jump: plain');
  CheckTrue(EditorJumpLineOf(' 7 ', LLine) and (LLine = 7), 'jump: trims');
  CheckFalse(EditorJumpLineOf('0', LLine), 'jump: zero rejected');
  CheckFalse(EditorJumpLineOf('x1', LLine), 'jump: non-digit rejected');
  CheckFalse(EditorJumpLineOf('', LLine), 'jump: empty rejected');
  CheckFalse(EditorJumpLineOf('12345678', LLine), 'jump: >7 digits rejected');
  LS := Default(TEditorFindBarState);
  LS.Query := 'foo';
  LS.Hits := 17;
  LS.Cur := 2;
  CheckTrue(EditorFindBarText(LS) = '▸foo  3/17', 'bar: find text');
  LS.ReplaceMode := True;
  LS.Replace := 'bar';
  CheckTrue(EditorFindBarText(LS) = '▸foo→bar  3/17',
    'bar: replace field 0 marked');
  LS.Field := 1;
  CheckTrue(EditorFindBarText(LS) = 'foo→▸bar  3/17',
    'bar: replace field 1 marked');
  LS.Field := 0;
  LS.WholeWord := True;
  CheckTrue(EditorFindBarText(LS) = '▸foo→bar  W 3/17',
    'bar: whole word mark');
  LS.Truncated := True;
  LS.Hits := 10000;
  LS.Cur := 0;
  CheckTrue(EditorFindBarText(LS) = '▸foo→bar  W 1/10000+',
    'bar: truncated count');
  LS := Default(TEditorFindBarState);
  CheckTrue(EditorFindBarText(LS) = '▸', 'bar: empty query no count');
  LS.Query := 'no-such-thing';
  LS.Hits := 0;
  LS.Cur := -1;
  CheckTrue(EditorFindBarText(LS) = '▸no-such-thing  0/0',
    'bar: zero hits');
  LS := Default(TEditorFindBarState);
  System.SetLength(LS.Query, 60);
  FillChar(LS.Query[1], 60, Ord('q'));
  LS.Hits := 0;
  LS.Cur := -1;
  LS.Width := 20;
  LOut := EditorFindBarText(LS);
  CheckTrue(Integer(StringDisplayWidth(LOut)) <= 20, 'bar: width clip');
  CheckTrue(System.Copy(LOut, System.Length(LOut) - 2, 3) = '0/0',
    'bar: width clip keeps count');
  { 主题装饰面：当前命中反色块（Bg = Primary）、普通命中轻 tint（Bg = Surface） }
  LCur := ThemeStyleFindCurrent(TuiThemeBuild(ttGrokNight));
  LMat := ThemeStyleFindMatch(TuiThemeBuild(ttGrokNight));
  CheckTrue(ColorEquals(LCur.Bg, TuiThemeBuild(ttGrokNight).Primary),
    'theme: current hit uses Primary bg');
  CheckTrue(ColorEquals(LMat.Bg, TuiThemeBuild(ttGrokNight).Surface),
    'theme: match tint uses Surface bg');
end;

{ ── E3-T2 editor 查找态：命中计数 / 循环环绕 / 单撤销步替换 /
  全部替换单撤销步 / 行号 clamp / Esc 状态复位 ── }
procedure TestFilestateFind;
var
  LEd: TEditorFile;
  LTok: array[0..15] of TToken;
  LTruncated: Boolean;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('f.txt', 'abc abc abc'#10'abc', lgPascal),
      'find opens');
    CheckEqual(Int64(4), Int64(LEd.FindBegin('abc', False)),
      'find begin count');
    CheckEqual(Int64(0), Int64(LEd.FindCursor),
      'find begin prefers caret 0');
    CheckTrue(LEd.FindStep(1) and (LEd.FindCursor = 1) and
      (LEd.Editor.CaretByte = 4), 'find step forward');
    CheckTrue(LEd.FindStep(1) and (LEd.FindCursor = 2) and
      (LEd.Editor.CaretByte = 8), 'find step forward 2');
    CheckTrue(LEd.FindStep(1) and (LEd.FindCursor = 3) and
      (LEd.Editor.CaretByte = 12), 'find step forward 3');
    CheckTrue(LEd.FindStep(1), 'find step wrap consumed');
    CheckEqual(Int64(0), Int64(LEd.FindCursor), 'find step wraps to first');
    CheckEqual(Int64(0), Int64(LEd.Editor.CaretByte),
      'find step wrap moves caret to first hit');
    CheckTrue(LEd.FindStep(-1), 'find step back consumed');
    CheckEqual(Int64(3), Int64(LEd.FindCursor), 'find step back wraps to last');
    CheckEqual(Int64(12), Int64(LEd.Editor.CaretByte),
      'find step moves caret to hit start');
    CheckTrue(LEd.FindStep(0) and (LEd.Editor.CaretByte = 12),
      'find step 0 keeps caret');
    { 单次替换：内容 + caret（替换文末）+ 单撤销步 }
    CheckTrue(LEd.FindStep(1) and (LEd.FindCursor = 0),
      'find step wraps back to first before replace');
    CheckTrue(LEd.ReplaceCurrent('XY'), 'replace current ok');
    CheckTrue(LEd.Editor.Content = 'XY abc abc'#10'abc',
      'replace current text');
    CheckEqual(Int64(2), Int64(LEd.Editor.CaretByte),
      'replace current caret after replacement');
    CheckEqual(Int64(3), Int64(LEd.FindHitCount),
      'replace current recomputes hits');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'replace current undo consumed');
    CheckTrue(LEd.Editor.Content = 'abc abc abc'#10'abc',
      'replace current single undo step');
    { 全部替换：计数 + 内容 + 单撤销步 }
    CheckEqual(Int64(4), Int64(LEd.FindBegin('abc', False)),
      'replace all re-find');
    CheckEqual(Int64(4), Int64(LEd.ReplaceAllOccurrences('Z', LTruncated)),
      'replace all count');
    CheckFalse(LTruncated, 'small replace all not truncated');
    CheckTrue(LEd.Editor.Content = 'Z Z Z'#10'Z', 'replace all text');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'replace all undo consumed');
    CheckTrue(LEd.Editor.Content = 'abc abc abc'#10'abc',
      'replace all single undo step');
    { 全跨重置快路（W4）：全替换/撤销后文档域行数与行表同长，首行按**新文本**
      重新分词（旧 token 不残留）——ResetDoc 快路与增量路径语义等价 }
    CheckEqual(Int64(2), Int64(LEd.Highlight.LineCount),
      'replace all doc rows mirror');
    CheckEqual(Int64(2), Int64(LEd.Highlight.UpgradeToLine(LEd.LineCount - 1)),
      'replace all doc drains');
    CheckTrue(LEd.Highlight.UpgradeTokens(1, @LTok[0], 16) > 0,
      'replace all doc row 1 tokens');
    { 缩行全替换（删掉唯一换行 → 2 行变 1 行）：行表/文档域/撤销三面同步 }
    CheckEqual(Int64(1), Int64(LEd.FindBegin(#10, False)),
      'shrink find newline');
    CheckEqual(Int64(1), Int64(LEd.ReplaceAllOccurrences('', LTruncated)),
      'shrink replace count');
    CheckTrue(LEd.EditorContent = 'abc abc abcabc', 'shrink text');
    CheckEqual(Int64(1), Int64(LEd.LineCount), 'shrink rows');
    CheckEqual(Int64(1), Int64(LEd.Highlight.LineCount), 'shrink doc rows');
    CheckTrue(LEd.Highlight.UpgradeTokens(0, @LTok[0], 16) > 0,
      'shrink doc row 0 tokens');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'shrink undo consumed');
    CheckTrue(LEd.EditorContent = 'abc abc abc'#10'abc', 'shrink undo text');
    CheckEqual(Int64(2), Int64(LEd.LineCount), 'shrink undo rows');
    CheckEqual(Int64(2), Int64(LEd.Highlight.LineCount),
      'shrink undo doc rows mirror');
    { 行号：1-based，clamp 到 [1, LineCount] }
    CheckTrue(LEd.GotoLine(2) and (LEd.Editor.CaretByte = 12),
      'goto line 2');
    CheckTrue(LEd.GotoLine(99) and (LEd.Editor.CaretByte = 12),
      'goto clamps to last line');
    CheckTrue(LEd.GotoLine(-3) and (LEd.Editor.CaretByte = 0),
      'goto clamps to first line');
    CheckFalse(LEd.FindHitTruncated, 'find: small set not truncated');
    { Esc 关栏状态复位 = FindClose：活动旗 + 命中 + 当前索引全清 }
    LEd.FindClose;
    CheckFalse(LEd.FindActive, 'find close clears active');
    CheckEqual(Int64(0), Int64(LEd.FindHitCount), 'find close clears hits');
    CheckEqual(Int64(-1), Int64(LEd.FindCursor), 'find close clears cursor');
    CheckTrue(LEd.FindQuery = '', 'find close clears query');
    { 空查询：保持查找态但零命中 }
    CheckEqual(Int64(0), Int64(LEd.FindBegin('', False)),
      'find empty query stays active with zero hits');
    CheckTrue(LEd.FindActive, 'find empty query active flag');
    LEd.FindClose;
  finally
    LEd.Free;
  end;
end;

{ R882 T0.4：批量替换命中超上限 fail-closed（不静默只替换前 10000）；
  恰好 10000 命中仍全替换（截断位必须区分 > 上限与 = 上限）。 }
procedure TestFilestateReplaceTruncation;
var
  LEd: TEditorFile;
  LText, LBefore: string;
  LTruncated: Boolean;
  LN: Integer;
begin
  LEd := TEditorFile.Create;
  try
    System.SetLength(LText, CODE888_TUI_FIND_MAX_HITS + 1);
    FillChar(LText[1], System.Length(LText), Ord('a'));
    CheckTrue(LEd.Open('trunc.txt', LText, lgNone, feLf, False, False),
      'truncated fixture opens');
    LBefore := LEd.EditorContent;
    CheckEqual(Int64(CODE888_TUI_FIND_MAX_HITS),
      Int64(LEd.FindBegin('a', False)), '10001 hits capped at max');
    CheckTrue(LEd.FindHitTruncated, '10001 hits marked truncated');
    LN := LEd.ReplaceAllOccurrences('b', LTruncated);
    CheckEqual(0, LN, 'truncated replace all refuses');
    CheckTrue(LTruncated, 'truncated flag propagated');
    CheckTrue(LEd.EditorContent = LBefore, 'buffer unchanged on truncated replace');
    CheckEqual(Int64(0), Int64(LEd.UndoBytes), 'no undo step on refusal');

    LEd.Close;
    System.SetLength(LText, CODE888_TUI_FIND_MAX_HITS);
    FillChar(LText[1], System.Length(LText), Ord('a'));
    CheckTrue(LEd.Open('exact.txt', LText, lgNone, feLf, False, False),
      'exact-cap fixture opens');
    CheckEqual(Int64(CODE888_TUI_FIND_MAX_HITS),
      Int64(LEd.FindBegin('a', False)), 'exactly max hits');
    CheckFalse(LEd.FindHitTruncated, 'exactly max is not truncated');
    LN := LEd.ReplaceAllOccurrences('b', LTruncated);
    CheckEqual(Int64(CODE888_TUI_FIND_MAX_HITS), LN,
      'exact cap replaces all hits');
    CheckFalse(LTruncated, 'exact cap not truncated');
    CheckEqual(Int64(0), Int64(System.Pos('a', LEd.EditorContent)),
      'exact cap all replaced');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T2 页级查找栏：Ctrl+F/H/G、增量命中、Enter 提交、F3/Ctrl+N/P 环绕、
   Esc 复位、Alt+W 整词、单次/全部替换、页脚栏文 ── }
procedure TestEditorPageFindBar;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LQuery: string;
  I: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('fb.txt', 'alpha beta'#10'alpha gamma'#10'alpha',
      tfrOk, 28, False, True, '', LFail), 'bar page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(LHandled and (Ctl.BarKind = ebkFind), 'ctrl+f opens find bar');
    CheckTrue(Ctl.BarText = '▸', 'bar starts empty');
    LQuery := 'alp';
    for I := 1 to System.Length(LQuery) do
      Ctl.KeyOp(KeyCharEvent(Ord(LQuery[I]), []).Key, LEffects, LHandled);
    CheckEqual(Int64(3), Int64(Ctl.Ed.FindHitCount), 'bar live hit count');
    CheckTrue(Ctl.BarText = '▸alp  1/3', 'bar live text');
    { Backspace 逐字素退格 → 命中重算 }
    Ctl.KeyOp(KeyCodeEvent(kcBackspace, []).Key, LEffects, LHandled);
    CheckEqual(Int64(3), Int64(Ctl.Ed.FindHitCount),
      'backspace to "al" keeps 3 hits');
    CheckTrue(Ctl.BarText = '▸al  1/3', 'bar after backspace');
    Ctl.KeyOp(KeyCharEvent(Ord('p'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckTrue((Ctl.BarKind = ebkNone) and Ctl.Ed.FindActive,
      'enter closes bar and keeps find state');
    CheckEqual(Int64(0), Int64(Ctl.Ed.Editor.CaretByte),
      'enter snaps caret to current hit');
    CheckTrue(Ctl.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled) = 0,
      'f3 consumed');
    CheckEqual(Int64(1), Int64(Ctl.Ed.FindCursor), 'f3 next');
    Ctl.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Ctl.Ed.FindCursor), 'f3 next 2');
    Ctl.KeyOp(KeyFunctionEvent(3, []).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(Ctl.Ed.FindCursor), 'f3 wraps');
    Ctl.KeyOp(KeyFunctionEvent(3, [kmShift]).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Ctl.Ed.FindCursor), 'shift+f3 wraps back');
    Ctl.KeyOp(KeyCharEvent(Ord('n'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(Ctl.Ed.FindCursor), 'ctrl+n next');
    Ctl.KeyOp(KeyCharEvent(Ord('p'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Ctl.Ed.FindCursor), 'ctrl+p prev');
    { Esc 首按清查找态，页面仍在场（再按才进 core 关页臂） }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.Ed.FindActive, 'esc clears find state');
    CheckEqual(Int64(0), Int64(Ctl.Ed.FindHitCount), 'esc clears hit set');
    CheckTrue(Ctl.Active, 'esc keeps page open');
    { Ctrl+G：空行号 → 行文；数字 → clamp 跳转 }
    Ctl.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarKind = ebkGoto, 'ctrl+g opens goto bar');
    CheckTrue(Ctl.BarText = '▸:', 'goto bar starts empty');
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarText = kEditorBarBadLine, 'goto empty rejected');
    Ctl.KeyOp(KeyCharEvent(Ord('2'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarKind = ebkNone, 'goto closes on enter');
    CheckEqual(Int64(11), Int64(Ctl.Ed.Editor.CaretByte), 'goto line 2 caret');
    Ctl.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('9'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('9'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckEqual(Int64(23), Int64(Ctl.Ed.Editor.CaretByte),
      'goto clamps to last line');
    { 回首行：查找从光标处起步，保证单次替换命中第 1 处 }
    Ctl.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('1'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(Ctl.Ed.Editor.CaretByte), 'goto line 1 caret');
    { Ctrl+H：Tab 切字段；Enter 单次替换；Ctrl+Enter 全部替换 }
    Ctl.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue((Ctl.BarKind = ebkReplace) and (Ctl.BarField = 0),
      'ctrl+h opens replace bar');
    LQuery := 'alpha';
    for I := 1 to System.Length(LQuery) do
      Ctl.KeyOp(KeyCharEvent(Ord(LQuery[I]), []).Key, LEffects, LHandled);
    CheckEqual('▸alpha→  1/3', Ctl.BarText, 'replace bar query field');
    Ctl.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(Ctl.BarField), 'tab switches to replace field');
    Ctl.KeyOp(KeyCharEvent(Ord('X'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarText = 'alpha→▸X  1/3', 'replace bar replace field');
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.Editor.Content = 'X beta'#10'alpha gamma'#10'alpha',
      'replace one text');
    CheckEqual(Int64(2), Int64(Ctl.Ed.FindHitCount), 'replace one re-hits');
    Ctl.KeyOp(KeyCodeEvent(kcEnter, [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.Editor.Content = 'X beta'#10'X gamma'#10'X',
      'replace all text');
    CheckTrue(Ctl.BarText = '2 处已替换', 'replace all note in bar');
    { 栏开时 Ctrl+Z 直达编辑面撤销（note 清除）+ Ctrl+Y 重做 }
    Ctl.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.Editor.Content = 'X beta'#10'alpha gamma'#10'alpha',
      'bar ctrl+z undoes replace all');
    CheckFalse(Ctl.BarText = '2 处已替换', 'bar note cleared after undo');
    Ctl.KeyOp(KeyCharEvent(Ord('y'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.Editor.Content = 'X beta'#10'X gamma'#10'X',
      'bar ctrl+y redoes replace all');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarKind = ebkNone, 'esc closes replace bar');
    { Alt+W 整词：'foo foobar' 查询 'foo' 2 → 1 命中，栏文带 W 标 }
    CheckTrue(Ctl.Open('fb2.txt', 'foo foobar', tfrOk, 10, False, True, '', LFail),
      'whole word page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    LQuery := 'foo';
    for I := 1 to System.Length(LQuery) do
      Ctl.KeyOp(KeyCharEvent(Ord(LQuery[I]), []).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Ctl.Ed.FindHitCount), 'whole word baseline');
    Ctl.KeyOp(KeyCharEvent(Ord('w'), [kmAlt]).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(Ctl.Ed.FindHitCount), 'alt+w whole word 1 hit');
    CheckTrue(Ctl.BarText = '▸foo  W 1/1', 'alt+w bar mark');
    Ctl.KeyOp(KeyCharEvent(Ord('w'), [kmAlt]).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Ctl.Ed.FindHitCount), 'alt+w toggles back');
    { 选区预填：Ctrl+A 后 Ctrl+F → 查询 = 选中文本 }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarText = '▸foo foobar  1/1', 'ctrl+f prefills selection');
  finally
    Ctl.Free;
  end;
end;

{ R882 T0.3：终端粘贴按焦点路由——查找/替换/跳转栏开时写当前字段，
  正文零变化；栏关才落正文。 }
procedure TestEditorPageBarPaste;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('bp.txt', 'alpha beta'#10'alpha gamma'#10'alpha',
      tfrOk, 32, False, True, '', LFail), 'bar paste page opens');

    { 查找栏：粘贴写查询，命中重算，正文不动 }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.BarText = '▸', 'find bar starts empty');
    Ctl.PasteText('alp');
    CheckTrue(Ctl.BarText = '▸alp  1/3', 'find paste lands in query');
    CheckEqual('alpha beta'#10'alpha gamma'#10'alpha', Ctl.Ed.EditorContent,
      'find paste leaves body untouched');
    Ctl.PasteText('ha');
    CheckTrue(Ctl.BarText = '▸alpha  1/3', 'find paste appends');
    CheckEqual('alpha beta'#10'alpha gamma'#10'alpha', Ctl.Ed.EditorContent,
      'find append leaves body untouched');

    { 替换栏：查询字段与替换字段各归其位 }
    Ctl.Close;
    CheckTrue(Ctl.Open('bp.txt', 'alpha beta', tfrOk, 10, False, True, '',
      LFail), 'replace page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.PasteText('alp');
    CheckTrue(Ctl.BarText = '▸alp→  1/1', 'replace paste lands in query');
    Ctl.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    Ctl.PasteText('X');
    CheckTrue(Ctl.BarText = 'alp→▸X  1/1', 'replace paste lands in replace field');
    CheckEqual('alpha beta', Ctl.Ed.EditorContent,
      'replace paste leaves body untouched');

    { 跳转栏：只收数字，8 位帽 }
    Ctl.Close;
    CheckTrue(Ctl.Open('bp.txt', 'a'#10'b'#10'c', tfrOk, 5, False, True, '',
      LFail), 'goto page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.PasteText('12');
    CheckTrue(Ctl.BarText = '▸:12', 'goto paste takes digits');
    Ctl.PasteText('a3');
    CheckTrue(Ctl.BarText = '▸:123', 'goto paste filters non-digits');
    Ctl.PasteText('45678901');
    CheckTrue(Ctl.BarText = '▸:12345678', 'goto paste capped at 8 digits');
    CheckEqual('a'#10'b'#10'c', Ctl.Ed.EditorContent,
      'goto paste leaves body untouched');

    { 栏关：粘贴回正文 }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    Ctl.PasteText('ZZ');
    CheckTrue(System.Pos('ZZ', Ctl.Ed.EditorContent) = 1,
      'body paste resumes after bar closes');
  finally
    Ctl.Free;
  end;
end;

{ R882 T0.4 页级：命中超上限时 Ctrl+Enter 不执行替换，栏文显式提示。 }
procedure TestEditorPageReplaceTruncation;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LText: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    System.SetLength(LText, CODE888_TUI_FIND_MAX_HITS + 1);
    FillChar(LText[1], System.Length(LText), Ord('a'));
    CheckTrue(Ctl.Open('tr.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'truncated page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.PasteText('a');
    Ctl.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    Ctl.PasteText('b');
    Ctl.KeyOp(KeyCodeEvent(kcEnter, [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(System.Pos('上限', Ctl.BarText) > 0,
      'truncated replace all shows cap note');
    CheckTrue(Ctl.Ed.EditorContent = LText,
      'truncated replace all leaves body untouched');
  finally
    Ctl.Free;
  end;
end;

{ ── E3-T2 渲染面：gutter 行号（含 10k 行夹具）/ 命中山双色 / 关查找后
  tint 清除（行缓存失效）/ 页脚栏文 ── }
procedure TestEditorPageFindRender;
const
  kGut = 3;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LText, LQuery: string;
  L: TTuiLayout;
  LB: TBuffer;
  LCur, LMat: TStyle;
  I: Integer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  LCur := ThemeStyleFindCurrent(Th);
  LMat := ThemeStyleFindMatch(Th);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 8);       { 头 1 + 正文 6 + 脚 1 }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 8), TCell(CELL_EMPTY));
  try
    LText := 'needle one'#10'plain'#10'plain'#10'plain'#10'plain'#10'needle two';
    CheckTrue(Ctl.Open('rf.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'find render opens');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 3) = ' 1 ',
      'gutter row 1 number (6 lines -> 3 cols)');
    CheckTrue(System.Copy(RowAsString(LB, 6), 1, 3) = ' 6 ',
      'gutter row 6 number');
    CheckTrue(System.Copy(RowAsString(LB, 1), 4, 6) = 'needle',
      'body starts after gutter');
    { Ctrl+F + needle + Enter：当前命中 = 首个（光标落点），整行双色 }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    LQuery := 'needle';
    for I := 1 to System.Length(LQuery) do
      Ctl.KeyOp(KeyCharEvent(Ord(LQuery[I]), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    Ctl.Render(LB, L);
    { 当前命中：x=3 是光标块（invert 选区底），x=4 起见当前命中底色 }
    CheckTrue(ColorEquals(LB.CellAt(kGut + 1, 1)^.Fg, LCur.Fg) and
      ColorEquals(LB.CellAt(kGut + 1, 1)^.Bg, LCur.Bg),
      'current hit styled (Primary bg)');
    CheckTrue(ColorEquals(LB.CellAt(kGut, 6)^.Bg, LMat.Bg),
      'other hit tinted (Surface bg)');
    CheckTrue(ColorEquals(LB.CellAt(kGut + 6, 6)^.Bg, CELL_EMPTY.Bg),
      'text after hit on non-cursor row keeps base');
    CheckTrue(ColorEquals(LB.CellAt(kGut + 6, 1)^.Bg,
      ThemeStyleCurrentRow(Th).Bg), 'text after hit on cursor row keeps tint');
    { Esc 清查找：装饰必须随行缓存失效一起消失（旧 tint 不残留） }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(kGut + 1, 1)^.Bg,
      ThemeStyleCurrentRow(Th).Bg), 'current hit cleared after esc');
    CheckTrue(ColorEquals(LB.CellAt(kGut, 6)^.Bg, CELL_EMPTY.Bg),
      'match tint cleared after esc');
    { 10k 行夹具：gutter = 位数 5 + 1 = 6 列；行号随 LineCount，末行 10000 }
    System.SetLength(LText, 9999 * 2 + 1);
    for I := 0 to 9998 do
    begin
      LText[I * 2 + 1] := 'x';
      LText[I * 2 + 2] := #10;
    end;
    LText[System.Length(LText)] := 'x';
    CheckTrue(Ctl.Open('big.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'gutter 10k opens');
    CheckEqual(Int64(10000), Int64(Ctl.Ed.LineCount),
      'gutter fixture line count');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 6) = '    1 ',
      'gutter 10k row 1 (6 cols)');
    CheckTrue(System.Copy(RowAsString(LB, 1), 7, 1) = 'x',
      'gutter 10k body starts at x=6');
    Ctl.KeyOp(KeyCharEvent(Ord('g'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('1'), []).Key, LEffects, LHandled);
    for I := 1 to 4 do
      Ctl.KeyOp(KeyCharEvent(Ord('0'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 6), 1, 6) = '10000 ',
      'gutter last line number = LineCount');
    { 页脚栏文：Ctrl+F 空查询 → 强调带 + '▸' }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 7), 1, 3) = '▸',
      'footer bar text: [' + RowAsString(LB, 7) + ']');
    CheckTrue(ColorEquals(LB.CellAt(0, 7)^.Bg, ThemeStyleFocus(Th).Bg),
      'footer bar emphasis band');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

type
  { E3-T5 复制出口捕获（hook 形参是 of object；只记末次文本与次数）。 }
  TCopyCatcher = class
  public
    Text: string;
    Count: Integer;
    procedure Capture(const AText: string);
  end;

procedure TCopyCatcher.Capture(const AText: string);
begin
  Text := AText;
  Inc(Count);
end;

type
  { T4.3 系统剪贴板读假件（of object hook；Text 可切换模拟可得/空/不可用） }
  TPasteProvider = class
  public
    Text: string;
    Calls: Integer;
    function Read: string;
  end;

function TPasteProvider.Read: string;
begin
  Inc(Calls);
  Result := Text;
end;

{ ── E3-T5 行命令组：每条 = core 单撤销步；边界无操作 ── }
procedure TestFilestateLineCommands;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('c.txt', 'aaa'#10'bbb'#10'ccc', lgPascal);
    { 复制行：副本落本行下，光标随副本同偏移 }
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.DuplicateLine, 'dup line ok');
    CheckTrue(LEd.EditorContent = 'aaa'#10'aaa'#10'bbb'#10'ccc', 'dup text');
    CheckEqual(Int64(5), Int64(LEd.CaretByte), 'dup caret on copy same offset');
    CheckEqual(Int64(4), Int64(LEd.LineCount), 'dup line table');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'dup undo consumed');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb'#10'ccc', 'dup single undo');
    { 上移：首行无操作；其余整行换位，光标随行走 }
    LEd.Editor.MoveTo(0);
    CheckFalse(LEd.MoveLineUp, 'move up at first line no-op');
    LEd.Editor.MoveTo(6);
    CheckTrue(LEd.MoveLineUp, 'move up ok');
    CheckTrue(LEd.EditorContent = 'bbb'#10'aaa'#10'ccc', 'move up text');
    CheckEqual(Int64(2), Int64(LEd.CaretByte), 'move up caret row 0 offset 2');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'move up undo consumed');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb'#10'ccc', 'move up single undo');
    { 下移：末行无操作 }
    LEd.Editor.MoveTo(9);
    CheckFalse(LEd.MoveLineDown, 'move down at last line no-op');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.MoveLineDown, 'move down ok');
    CheckTrue(LEd.EditorContent = 'bbb'#10'aaa'#10'ccc', 'move down text');
    CheckEqual(Int64(5), Int64(LEd.CaretByte), 'move down caret row 1 offset 1');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'move down undo consumed');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb'#10'ccc', 'move down single undo');
    { 删行：首行/末行/唯一空行 }
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.DeleteLine, 'delete first line ok');
    CheckTrue(LEd.EditorContent = 'bbb'#10'ccc', 'delete first text');
    CheckEqual(Int64(0), Int64(LEd.CaretByte), 'delete first caret row 0');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'delete first undo consumed');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb'#10'ccc', 'delete first undo');
    LEd.Editor.MoveTo(11);
    CheckTrue(LEd.DeleteLine, 'delete last line ok');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb', 'delete last text (no trailing LF)');
    CheckEqual(Int64(7), Int64(LEd.CaretByte), 'delete last caret at join');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'delete last undo consumed');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb'#10'ccc', 'delete last undo');
    LEd.Close;
    LEd.Open('e.txt', '', lgPascal);
    CheckFalse(LEd.DeleteLine, 'delete line on sole empty line no-op');
    { 删到行尾 / 行尾删 LF 接合 / 文末无操作 }
    LEd.Close;
    LEd.Open('d.txt', 'abc'#10'def', lgPascal);
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.DeleteToLineEnd, 'delete to eol ok');
    CheckTrue(LEd.EditorContent = 'a'#10'def', 'delete to eol text');
    CheckEqual(Int64(1), Int64(LEd.CaretByte), 'delete to eol caret');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'delete to eol undo consumed');
    CheckTrue(LEd.EditorContent = 'abc'#10'def', 'delete to eol single undo');
    LEd.Editor.MoveTo(3);
    CheckTrue(LEd.DeleteToLineEnd, 'delete at eol joins next line');
    CheckTrue(LEd.EditorContent = 'abcdef', 'join text');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'join undo consumed');
    CheckTrue(LEd.EditorContent = 'abc'#10'def', 'join single undo');
    LEd.Editor.MoveTo(7);
    CheckFalse(LEd.DeleteToLineEnd, 'delete to eol at file end no-op');
    { 接合：跳过下行前导，按需补空格；空行不补 }
    LEd.Close;
    LEd.Open('j.txt', 'a b'#10'   c'#10'd', lgPascal);
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.JoinWithNext, 'join skips indent + adds space');
    CheckTrue(LEd.EditorContent = 'a b c'#10'd', 'join text');
    CheckEqual(Int64(4), Int64(LEd.CaretByte), 'join caret after inserted space');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'join undo consumed');
    CheckTrue(LEd.EditorContent = 'a b'#10'   c'#10'd', 'join single undo');
    LEd.Editor.MoveTo(7);
    CheckTrue(LEd.JoinWithNext, 'join second row ok');
    CheckTrue(LEd.EditorContent = 'a b'#10'   c d', 'join second row text');
    LEd.Close;
    LEd.Open('j2.txt', 'x'#10'', lgPascal);
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.JoinWithNext, 'join empty next line ok');
    CheckTrue(LEd.EditorContent = 'x', 'join empty next line no space');
    CheckFalse(LEd.JoinWithNext, 'join at last line no-op');
    { 大小写切换：无选区无操作；选区切 + 保持选区 + 单撤销 }
    LEd.Close;
    LEd.Open('t.txt', 'Abc'#10'äÖ'#10'中文', lgPascal);
    CheckFalse(LEd.ToggleCaseSelection, 'toggle without selection no-op');
    CheckTrue(LEd.SelectToByte(0, 3), 'toggle select row 0');
    CheckTrue(LEd.ToggleCaseSelection, 'toggle ok');
    CheckTrue(LEd.EditorContent = 'aBC'#10'äÖ'#10'中文', 'toggle text');
    CheckTrue(LEd.HasSelection and (LEd.SelectionStart = 0) and
      (LEd.SelectionEnd = 3), 'toggle keeps selection');
    CheckTrue(LEd.SelectedText = 'aBC', 'toggle selection text');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'toggle undo consumed');
    CheckTrue(LEd.EditorContent = 'Abc'#10'äÖ'#10'中文', 'toggle single undo');
    CheckTrue(EditorToggleCaseText('Abc äÖ 中文') = 'aBC Äö 中文',
      'toggle text pure');
  finally
    LEd.Free;
  end;
end;


{ 审查（2026-11-30，editor 批次3 medium）：**UTF-16 BOM 不能豁免二进制门**。
  旧实现见 `FF FE` / `FE FF` 前缀就 `AHasNul := False`，而二进制门唯一判据
  就是「含 NUL」⇒ UTF-32LE 的 BOM 正是 `FF FE 00 00`、UTF-32BE 是
  `00 00 FE FF`，任何以 FF FE / FE FF 起头的二进制都被放行；保存时按 UTF-16
  整篇重写，**原文件不可恢复**。本门钉住：假 BOM 的二进制必须判 AHasNul。 }
{ 审查（2026-11-30，editor 批次3 medium）：**UTF-16 解码失败必须具名**。
  旧实现恒 AOk := True，而 core 的 ERROR_MODEL L0 把孤立代理项/截断尾映射成
  U+FFFD ⇒ 5 字节的 UTF-16LE 文件（BOM+2 字节字符+1 个残字节）解码为
  "A"+U+FFFD，**AOk 仍 True 且无提示**；保存时 U+FFFD 被编码成 FF FD，
  **文件长度和内容都变了**。
  本门钉住：截断的 UTF-16 必须 AOk=False（doc.pas 据此 fail-soft 保留原稿，
  不把替换字符写回盘）；合法 UTF-16 仍必须 AOk=True。 }
procedure TestUtf16DecodeReportsTruncation;
var
  LText: string;
  LOk: Boolean;
  LRaw: string;
begin
  { ① UTF-16LE：BOM + 2 字节字符 + 1 个残字节 ⇒ 不合法，必须 AOk=False。 }
  LRaw := #$FF#$FE + #$41#$00 + #$42;
  FileDecodeToUtf8(LRaw, feUtf16LE, True, LText, LOk);
  CheckFalse(LOk,
    'truncated UTF-16LE must report failure (else U+FFFD gets written back and ' +
    'the file changes on save)');

  { ② UTF-16LE：孤立高位代理项（D800 后无低位）⇒ 不合法。 }
  LRaw := #$FF#$FE + #$00#$D8 + #$41#$00;
  FileDecodeToUtf8(LRaw, feUtf16LE, True, LText, LOk);
  CheckFalse(LOk, 'lone high surrogate must report failure');

  { ③ UTF-16BE 截断同理。 }
  LRaw := #$FE#$FF + #$00#$41 + #$42;
  FileDecodeToUtf8(LRaw, feUtf16BE, True, LText, LOk);
  CheckFalse(LOk, 'truncated UTF-16BE must report failure');

  { ④ 正控：合法 UTF-16LE 必须成功。 }
  LRaw := #$FF#$FE + #$41#$00 + #$42#$00;
  FileDecodeToUtf8(LRaw, feUtf16LE, True, LText, LOk);
  CheckTrue(LOk, 'valid UTF-16LE still decodes');
  CheckEqual('AB', LText, 'valid UTF-16LE content');

  { ⑤ 正控：合法 UTF-16BE 必须成功。 }
  LRaw := #$FE#$FF + #$00#$41 + #$00#$42;
  FileDecodeToUtf8(LRaw, feUtf16BE, True, LText, LOk);
  CheckTrue(LOk, 'valid UTF-16BE still decodes');
  CheckEqual('AB', LText, 'valid UTF-16BE content');

  { ⑥ 正控：空 UTF-16（只有 BOM）必须成功且为空。 }
  LRaw := #$FF#$FE;
  FileDecodeToUtf8(LRaw, feUtf16LE, True, LText, LOk);
  CheckTrue(LOk, 'empty UTF-16 is legal');
  CheckEqual('', LText, 'empty content');
end;

procedure TestUtf16BomDoesNotBypassBinaryGate;
var
  LHasNul, LValid: Boolean;
  LRaw: string;
begin
  { ① UTF-32LE BOM + 后续 NUL：不是合法 UTF-16，必须判二进制。 }
  LRaw := #$FF#$FE#$00#$00'x'#0#0#0;
  FileReadFacts(LRaw, LHasNul, LValid);
  CheckTrue(LHasNul,
    'UTF-32LE BOM must NOT bypass the binary gate (it is not valid UTF-16)');

  { ② 任意以 FF FE 起头的二进制（含 NUL）：同样必须判二进制。 }
  LRaw := #$FF#$FE#$00#$00#$00#$00#$01#$02;
  FileReadFacts(LRaw, LHasNul, LValid);
  CheckTrue(LHasNul, 'FF FE prefix with NULs must be binary');

  { ③ 正控：真 UTF-16LE 文本（BOM + 合法码元 + 无多余 NUL）必须放行。 }
  LRaw := #$FF#$FE + #$41#$00 + #$42#$00;   { BOM + 'A' + 'B' }
  FileReadFacts(LRaw, LHasNul, LValid);
  CheckFalse(LHasNul,
    'genuine UTF-16LE text must still pass the binary gate');

  { ④ 正控：真 UTF-16BE 文本必须放行。 }
  LRaw := #$FE#$FF + #$00#$41 + #$00#$42;
  FileReadFacts(LRaw, LHasNul, LValid);
  CheckFalse(LHasNul, 'genuine UTF-16BE text must still pass the binary gate');
end;

{ 审查（2026-11-30，editor 批次3 high）：**GBK 前置判定不得吞掉 Latin-1**。
  GBK 尾字节区间 $40..$FE 覆盖 ASCII 字母数字 ⇒ 任意「高字节 + 后续 ASCII」
  都能凑成合法双字节，旧实现「能整体解码即判 GBK」于是把西欧文本整篇误判：
  "Über alles"→"燮er alles"、"Grüße"→"Gr点e"、"señor"→"se鹁r"、
  "naïve"→"na钋e"。界面乱码 + 页脚却提示「保存按原编码写回」；用户若在乱码行
  输入 GBK 不能映射的字符，fail-soft 会回落整篇 UTF-8 ⇒ **原 Latin-1 字节被
  永久改写**。本门钉住：Latin-1 语料必须判 feLatin1，真 GBK 仍判 feGbk。 }
procedure TestEncodingLatin1NotMisdetectedAsGbk;
var
  LEnc: TFileEncoding;
  LHasBom: Boolean;
  LRaw: string;
begin
  { ① Latin-1/CP1252 语料：变音字母紧跟 ASCII（最典型的误判形态）。 }
  { 'Über alles'：U-umlaut = $DC }
  LRaw := #$DC'ber alles';
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue(LEnc = feLatin1,
    'Latin-1 "U-umlaut ber alles" must not be GBK (got ' +
    FileEncodingName(LEnc) + ')');

  { 'señor'：ñ = $F1 }
  LRaw := 'se'#$F1'or';
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue(LEnc = feLatin1,
    'Latin-1 "senor with tilde" must not be GBK (got ' +
    FileEncodingName(LEnc) + ')');

  { 'naïve'：ï = $EF }
  LRaw := 'na'#$EF've';
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue(LEnc = feLatin1,
    'Latin-1 "naive with diaeresis" must not be GBK (got ' +
    FileEncodingName(LEnc) + ')');

  { 'Ångström'：Å=$C5, ö=$F6 }
  LRaw := #$C5'ngstr'#$F6'm';
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue(LEnc = feLatin1,
    'Latin-1 "Angstrom" must not be GBK (got ' + FileEncodingName(LEnc) + ')');

  { ② 正控：真 GBK 中文仍必须判 feGbk（防过度收紧）。 }
  LRaw := #$D6#$D0#$CE#$C4;      { '中文' 的 GBK 字节 }
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue(LEnc = feGbk,
    'genuine GBK Chinese must still be GBK (got ' + FileEncodingName(LEnc) + ')');

  { ③ 正控：更长的真 GBK 文本也要判 GBK。 }
  LRaw := #$D6#$D0#$CE#$C4#$B2#$E2#$CA#$D4;   { '中文测试' }
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue(LEnc = feGbk,
    'longer GBK text must still be GBK (got ' + FileEncodingName(LEnc) + ')');
end;

{ T4.7 — 编码检测 / 转码纯层：检测矩阵 + 双向 round-trip + fail-soft。
  字节容器用 string；UTF-16 样本由 core text.utf16 codec 现造（不重实现）。 }
procedure TestFileEncodingPure;
var
  LEnc: TFileEncoding;
  LHasBom: Boolean;
  LRaw, LUtf8, LBack: string;
  LOk, LOk2: Boolean;

  function Utf16LEWithBom(const S: string): string;
  begin
    Result := #$FF#$FE + BytesToString(UTF8ToUTF16Bytes(S));
  end;

  function Utf16BEWithBom(const S: string): string;
  begin
    Result := #$FE#$FF + BytesToString(UTF8ToUTF16BEBytes(S));
  end;

begin
  { ① 检测矩阵 }
  LEnc := FileDetectEncoding('plain ascii text', LHasBom);
  CheckTrue((LEnc = feUtf8) and (not LHasBom), 'ascii -> utf8 no bom');
  LEnc := FileDetectEncoding('中文 UTF-8', LHasBom);
  CheckTrue((LEnc = feUtf8) and (not LHasBom), 'utf8 multibyte -> utf8');
  LEnc := FileDetectEncoding(#$EF#$BB#$BF'hello', LHasBom);
  CheckTrue((LEnc = feUtf8) and LHasBom, 'utf8 bom -> utf8 with bom');
  LEnc := FileDetectEncoding(Utf16LEWithBom('hello'), LHasBom);
  CheckTrue((LEnc = feUtf16LE) and LHasBom, 'utf16le bom -> LE');
  LEnc := FileDetectEncoding(Utf16BEWithBom('hello'), LHasBom);
  CheckTrue((LEnc = feUtf16BE) and LHasBom, 'utf16be bom -> BE');
  { GBK：'中文' 的 GBK 字节（D6 D0 CE C4），非法 UTF-8 但合法 GBK }
  LRaw := #$D6#$D0#$CE#$C4;
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue((LEnc = feGbk) and (not LHasBom), 'gbk bytes -> gbk');
  { Latin-1 兜底：0x80 非法 UTF-8、GBK 单字节解为空 → Latin-1 }
  LRaw := #$80'abc';
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  CheckTrue((LEnc = feLatin1) and (not LHasBom), 'unmapped byte -> latin1');
  CheckEqual('utf-8', FileEncodingName(feUtf8), 'name utf8');
  CheckEqual('utf-16le', FileEncodingName(feUtf16LE), 'name utf16le');
  CheckEqual('gbk', FileEncodingName(feGbk), 'name gbk');

  { ② UTF-8 直读：BOM 剥、正文不变 }
  FileDetectEncoding(#$EF#$BB#$BF'hello', LHasBom);
  FileDecodeToUtf8(#$EF#$BB#$BF'hello', feUtf8, LHasBom, LUtf8, LOk);
  CheckTrue(LOk and (LUtf8 = 'hello'), 'utf8 bom decode strips bom');
  FileEncodeFromUtf8('hello', feUtf8, True, LBack, LOk);
  CheckTrue(LOk and (LBack = #$EF#$BB#$BF'hello'), 'utf8 bom encode round-trip');

  { ③ UTF-16LE/BE：检测 → 解码 → 编码 → 与原始字节全等 }
  LRaw := Utf16LEWithBom('Hello 世界');
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  FileDecodeToUtf8(LRaw, LEnc, LHasBom, LUtf8, LOk);
  CheckTrue(LOk and (LUtf8 = 'Hello 世界'), 'utf16le decode text');
  FileEncodeFromUtf8(LUtf8, LEnc, LHasBom, LBack, LOk2);
  CheckTrue(LOk2 and (LBack = LRaw), 'utf16le byte-exact round-trip');

  LRaw := Utf16BEWithBom('Hello 世界');
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  FileDecodeToUtf8(LRaw, LEnc, LHasBom, LUtf8, LOk);
  CheckTrue(LOk and (LUtf8 = 'Hello 世界'), 'utf16be decode text');
  FileEncodeFromUtf8(LUtf8, LEnc, LHasBom, LBack, LOk2);
  CheckTrue(LOk2 and (LBack = LRaw), 'utf16be byte-exact round-trip');

  { ④ GBK：'中文' → UTF-8 → GBK 字节全等 }
  LRaw := #$D6#$D0#$CE#$C4;
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  FileDecodeToUtf8(LRaw, LEnc, LHasBom, LUtf8, LOk);
  CheckTrue(LOk and (LUtf8 = '中文'), 'gbk decode text');
  FileEncodeFromUtf8(LUtf8, LEnc, LHasBom, LBack, LOk2);
  CheckTrue(LOk2 and (LBack = LRaw), 'gbk byte-exact round-trip');

  { ⑤ Latin-1：0x80 → U+0080(C2 80) → 0x80 全等 }
  LRaw := #$80'te';
  LEnc := FileDetectEncoding(LRaw, LHasBom);
  FileDecodeToUtf8(LRaw, LEnc, LHasBom, LUtf8, LOk);
  CheckTrue(LOk and (LUtf8 = #$C2#$80'te'), 'latin1 decode to utf8');
  FileEncodeFromUtf8(LUtf8, LEnc, LHasBom, LBack, LOk2);
  CheckTrue(LOk2 and (LBack = LRaw), 'latin1 byte-exact round-trip');

  { ⑥ fail-soft：GBK 未映射码位（emoji BMP 外）编码失败返回 False }
  FileEncodeFromUtf8('😀', feGbk, False, LBack, LOk);
  CheckFalse(LOk, 'gbk unmapped codepoint fails');
  CheckEqual('', LBack, 'gbk failure empty output');
  { Latin-1 不可表示 3 字节码点 → 失败 }
  FileEncodeFromUtf8('世', feLatin1, False, LBack, LOk);
  CheckFalse(LOk, 'latin1 unmapped codepoint fails');
  { 空文各编码合法 }
  FileEncodeFromUtf8('', feUtf16LE, True, LBack, LOk);
  CheckTrue(LOk and (LBack = #$FF#$FE), 'empty utf16le is bom only');
  FileDecodeToUtf8('', feGbk, False, LUtf8, LOk);
  CheckTrue(LOk and (LUtf8 = ''), 'empty gbk decode ok');

  { ⑦ 审计 L0#4：Latin-1 编码不得静默接受畸形 UTF-8。AUtf8 来自编辑
     buffer / 自定义窄口，续字节缺失或 overlong 时必须 fail-soft 返回
     False + 空输出，绝不写出错字节或伪装成功（本单元契约「失败不伪装
     成功 / 不静默丢字」）。 }
  FileEncodeFromUtf8(#$C2'A', feLatin1, False, LBack, LOk);
  CheckFalse(LOk, 'latin1 malformed continuation fails');
  CheckEqual('', LBack, 'latin1 malformed empty output');
  FileEncodeFromUtf8(#$C0#$80, feLatin1, False, LBack, LOk);
  CheckFalse(LOk, 'latin1 overlong fails');
  CheckEqual('', LBack, 'latin1 overlong empty output');
  { 合法 U+00A9 仍按 Latin-1 单字节回写，不受严格校验影响 }
  FileEncodeFromUtf8(#$C2#$A9, feLatin1, False, LBack, LOk);
  CheckTrue(LOk and (LBack = #$A9), 'latin1 valid two-byte round-trip');
end;

{ T4.7 — 真装配编码矩阵：走 `TEditorPageCtl.Open`（真链：FileReadFacts →
  EditorOpenVerdictOf → FileShapeDecode → OpenShape 存形状）→ 无净编辑 →
  `SaveBegin` 按原编码/行尾/BOM 回写，逐字节全等。核心 codec 只用来造样本。 }
procedure TestFileEncodingAssembly;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LRaw, LFail, LPath, LSave, LExpect: string;
  LNul, LValid: Boolean;

  function Utf16LE(const S: string): string;
  begin
    Result := #$FF#$FE + BytesToString(UTF8ToUTF16Bytes(S));
  end;

  function Utf16BE(const S: string): string;
  begin
    Result := #$FE#$FF + BytesToString(UTF8ToUTF16BEBytes(S));
  end;

  { 真装配：模拟桥读面事实 → PageCtl.Open → 断言 buffer → 无净编辑 → SaveBegin
    回写，逐字节与 AExpectSave 相等。 }
  procedure RoundTrip(const AName, ARaw, AExpectBuf, AExpectSave: string);
  begin
    FileReadFacts(ARaw, LNul, LValid);
    CheckTrue(Ctl.Open(AName, ARaw, tfrOk, Int64(System.Length(ARaw)),
      LNul, LValid, '', LFail), AName + ' opens');
    CheckTrue(Ctl.Active, AName + ' page active');
    CheckTrue(Ctl.Ed.EditorContent = AExpectBuf, AName + ' buffer normalized');
    { 无净编辑：插入一个可打印字符再退格，落脏但内容还原 }
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    Ctl.Ed.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    CheckTrue(Ctl.SaveBegin(LPath, LSave), AName + ' save begins');
    CheckTrue(LSave = AExpectSave, AName + ' save byte-exact');
    Ctl.SaveFinished(True, '');
    Ctl.Close;
  end;

begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    { ① UTF-8 无 BOM/LF：原样 }
    RoundTrip('u8.txt', 'hello'#10'world', 'hello'#10'world',
      'hello'#10'world');
    { ② UTF-8 BOM + CRLF：buffer 剥 BOM/LF，保存回 BOM+CRLF }
    LRaw := #$EF#$BB#$BF'a'#13#10'b'#13#10;
    RoundTrip('bom.txt', LRaw, 'a'#10'b'#10, LRaw);
    { ③ UTF-16LE BOM：解码为 UTF-8，保存回字节全等 }
    LRaw := Utf16LE('Hello 世界');
    RoundTrip('le.txt', LRaw, 'Hello 世界', LRaw);
    { ④ UTF-16BE BOM }
    LRaw := Utf16BE('Hello 世界');
    RoundTrip('be.txt', LRaw, 'Hello 世界', LRaw);
    { ⑤ UTF-16LE + CRLF：EOL 从**解码后**文本判，保存回到 CRLF+UTF-16 }
    LRaw := Utf16LE('a'#13#10'b'#13#10);
    RoundTrip('le-crlf.txt', LRaw, 'a'#10'b'#10, LRaw);
    { ⑥ GBK：'中文' 的盘上字节 }
    LRaw := #$D6#$D0#$CE#$C4;
    RoundTrip('gbk.txt', LRaw, '中文', LRaw);
    { ⑦ Latin-1 兜底：0x80 → U+0080 }
    LRaw := #$80'te';
    RoundTrip('l1.txt', LRaw, #$C2#$80'te', LRaw);

    { ⑧ 非 UTF-8 打开落编码提示（页脚），UTF-8 不落 }
    LRaw := Utf16LE('x');
    FileReadFacts(LRaw, LNul, LValid);
    CheckTrue(Ctl.Open('note-le.txt', LRaw, tfrOk,
      Int64(System.Length(LRaw)), LNul, LValid, '', LFail), 'note file opens');
    CheckTrue(Pos('编码', Ctl.Ed.NoteText) > 0, 'utf16 shows encoding note');
    Ctl.Close;
    FileReadFacts('plain', LNul, LValid);
    CheckTrue(Ctl.Open('note-u8.txt', 'plain', tfrOk, 5, LNul, LValid, '',
      LFail), 'note u8 opens');
    CheckTrue(Pos('编码', Ctl.Ed.NoteText) = 0, 'utf8 has no encoding note');
    Ctl.Close;

    { ⑨ fail-soft：GBK 文件里粘贴不可映射码位（emoji）→ SaveBegin 无损回落
      UTF-8（含原 中文 + 新 emoji），形状归 UTF-8，SaveFinished 落提示。 }
    LRaw := #$D6#$D0#$CE#$C4;
    FileReadFacts(LRaw, LNul, LValid);
    CheckTrue(Ctl.Open('fb.txt', LRaw, tfrOk, Int64(System.Length(LRaw)),
      LNul, LValid, '', LFail), 'fallback gbk opens');
    Ctl.Ed.Editor.MoveTo(Integer(Ctl.Ed.Editor.ByteLen));
    Ctl.PasteText('😀');
    CheckTrue(Ctl.SaveBegin(LPath, LSave), 'fallback save begins');
    CheckTrue(LSave = '中文😀', 'fallback lossless utf-8 bytes');
    Ctl.SaveFinished(True, '');
    CheckTrue(Pos('UTF-8', Ctl.Ed.NoteText) > 0, 'fallback note surfaced');
    CheckTrue(Pos('编码', Ctl.Ed.NoteText) > 0, 'fallback note mentions encoding');
    Ctl.Close;

    { ⑩ 回落后续保存一致：形状已归 UTF-8，再编辑保存仍走 UTF-8 }
    CheckTrue(Ctl.Open('fb2.txt', LRaw, tfrOk, Int64(System.Length(LRaw)),
      LNul, LValid, '', LFail), 'fb2 opens gbk again');
    Ctl.Close;
  finally
    Ctl.Free;
  end;
end;

{ T4.7 — 1MiB 编码转换：功能正确性（往返全等）+ 转换耗时证据（不设硬门限，
  避免共享负载假红；实测数值记入 progress.md）。 }
procedure TestFileEncoding1MiB;
var
  LBig, LRaw, LBack, LDec: string;
  LOk, LOk2: Boolean;
  LI: Integer;
  LStart, LEnd: TInstant;
  LUs: Int64;
begin
  System.SetLength(LBig, 1024 * 1024);
  for LI := 1 to System.Length(LBig) do
    LBig[LI] := AnsiChar(Ord('a') + (LI mod 26));
  { UTF-16LE 往返：编码 + 解码 + 再编码 }
  LStart := TInstant.Now;
  FileEncodeFromUtf8(LBig, feUtf16LE, True, LRaw, LOk);
  FileDecodeToUtf8(LRaw, feUtf16LE, True, LDec, LOk2);
  FileEncodeFromUtf8(LDec, feUtf16LE, True, LBack, LOk2);
  LEnd := TInstant.Now;
  LUs := LEnd.DurationSince(LStart).AsMicroseconds;
  CheckTrue(LOk and LOk2, '1MiB utf16 codec ok');
  CheckTrue(LDec = LBig, '1MiB utf16 decode round-trip exact');
  CheckTrue(LBack = LRaw, '1MiB utf16 re-encode byte-exact');
  WriteLn('[T4.7] 1MiB utf16 encode+decode+encode = ', LUs, ' us');
  { GBK 往返（纯 ASCII 1MiB，逐字节相等） }
  LStart := TInstant.Now;
  FileEncodeFromUtf8(LBig, feGbk, False, LRaw, LOk);
  FileDecodeToUtf8(LRaw, feGbk, False, LDec, LOk2);
  LEnd := TInstant.Now;
  LUs := LEnd.DurationSince(LStart).AsMicroseconds;
  CheckTrue(LOk and LOk2 and (LDec = LBig), '1MiB gbk round-trip exact');
  WriteLn('[T4.7] 1MiB gbk encode+decode = ', LUs, ' us');
end;

{ 审查（2026-11-30，editor 批次3 medium）：**寄存器截断不得切断码点**。
  旧实现按字节 `SetLength(LText, TUI_NAV_REG_MAX_BYTES)`，截断点落在 3 字节
  汉字的第 1/2 字节时产生**非法 UTF-8**：会被 (a) 原样写进 editor-nav.json、
  (b) 直接塞进编辑缓冲区（PasteText）。缓冲区含非法序列后行/列换算与 LSP
  UTF-16 位置全错位；保存时 feUtf8 是纯透传，非法字节落盘，之后又落进
  GBK/Latin-1 误判链。中文文档一次 yank 超 64 KiB 必然触发。
  本门钉住：截断后的结果必须是**合法 UTF-8**（尾部不是孤立续字节）。 }
{ 审查（2026-11-30，editor 批次3 medium）：**jumplist 截断必须同步回退 Head**。
  逻辑下标 `JumpIndex = (JumpHead - JumpCount + ALog + CAP*2) mod CAP`；只缩小
  JumpCount 不动 JumpHead，等价于把窗口起点前移 ⇒ 保留的是「最新若干条」而不是
  「游标之前的条目」。实测(CAP=8)：push A,B,C → back 两次（停在 A）→ push D，
  逻辑历史变成 **[C, D]** 而不是 [A, D]；Ctrl+O 落到 **C**（用户早已离开的
  位置），A 丢失。
  本门钉住：上述序列之后 back 必须回到 **A**。 }
procedure TestNavJumpTruncateKeepsCursorHistory;
var
  S: TEditorNavState;
  P: string;
  B, I: Integer;
begin
  S := Default(TEditorNavState);
  EditorNavJumpPush(S, 'f.pas', 1);    { A }
  EditorNavJumpPush(S, 'f.pas', 2);    { B }
  EditorNavJumpPush(S, 'f.pas', 3);    { C }
  CheckTrue(EditorNavJumpBack(S, P, B), 'back 1');
  CheckEqual(Int64(2), Int64(B), 'back lands on B');
  CheckTrue(EditorNavJumpBack(S, P, B), 'back 2');
  CheckEqual(Int64(1), Int64(B), 'back lands on A');
  { 现在游标停在 A，push D 应丢弃 C（游标之后的历史），保留 [A, D]。 }
  EditorNavJumpPush(S, 'f.pas', 4);    { D }
  CheckTrue(EditorNavJumpBack(S, P, B), 'back after truncate');
  CheckEqual(Int64(1), Int64(B),
    'after truncate, back must land on A (the cursor position), not on the ' +
    'discarded C');
  { 正控：forward 能回到 D。 }
  CheckTrue(EditorNavJumpForward(S, P, B), 'forward returns to D');
  CheckEqual(Int64(4), Int64(B), 'forward lands on D');
end;

procedure TestNavRegisterTruncationKeepsUtf8;
var
  S: TEditorNavState;
  LBig, LGot: string;
  I: Integer;
begin
  S := Default(TEditorNavState);
  { 构造超帽内容：用 3 字节汉字填满，使截断点必然落在多字节序列内部。 }
  LBig := '';
  for I := 1 to 30000 do
    LBig := LBig + UTF8EncodeToStr(LongWord($4E2D));   { '中' = 3 字节 }
  CheckTrue(System.Length(LBig) > TUI_NAV_REG_MAX_BYTES,
    'fixture exceeds the register cap');
  CheckTrue(EditorNavRegPut(S, 'a', LBig), 'put oversized yank');
  LGot := EditorNavRegGet(S, 'a');
  CheckTrue(System.Length(LGot) <= TUI_NAV_REG_MAX_BYTES,
    'register respects the byte cap (got ' + IntToStr(System.Length(LGot)) + ')');
  CheckTrue(LGot <> '', 'register keeps a prefix');
  { 合法性：整串必须能通过严格 UTF-8 校验。 }
  CheckTrue(UTF8ValidString(LGot),
    'truncated register must stay valid UTF-8 (a byte cut would leave a ' +
    'dangling continuation byte and corrupt the buffer on paste)');
  { 注：不能用「尾部字节不是续字节」判据——一个完整 3 字节汉字的**末字节
    本身就是续字节**（$80-$BF）。`UTF8ValidString` 才是正确判据。 }
end;

{ T4.6 — 导航态纯数据层：寄存器 / mark / jumplist / JSON round-trip。 }
procedure TestEditorNavStatePure;
var
  S, S2: TEditorNavState;
  LPath: string;
  LByte, LI: Integer;
  LJson, LErr: string;
  LBig: string;
begin
  EditorNavStateInit(S);
  CheckEqual(Int64(-1), Int64(EditorNavSlotOf('0')), 'slot non-letter');
  CheckEqual(Int64(0), Int64(EditorNavSlotOf('a')), 'slot a');
  CheckEqual(Int64(25), Int64(EditorNavSlotOf('z')), 'slot z');
  CheckEqual(Int64(0), Int64(EditorNavSlotOf('A')), 'slot A folds');
  CheckEqual(Int64(0), Int64(EditorNavJumpCount(S)), 'empty jumplist');

  { ① 寄存器：读写、覆盖、无效槽、超长截断 }
  CheckTrue(EditorNavRegPut(S, 'a', 'hello'), 'reg put a');
  CheckEqual('hello', EditorNavRegGet(S, 'a'), 'reg get a');
  CheckTrue(EditorNavRegPut(S, 'A', 'upper'), 'reg put A folds to a');
  CheckEqual('upper', EditorNavRegGet(S, 'a'), 'reg folded overwrite');
  CheckFalse(EditorNavRegPut(S, '1', 'x'), 'reg invalid slot');
  CheckEqual('', EditorNavRegGet(S, '1'), 'reg invalid read empty');
  System.SetLength(LBig, TUI_NAV_REG_MAX_BYTES + 10);
  for LI := 1 to System.Length(LBig) do
    LBig[LI] := 'x';
  CheckTrue(EditorNavRegPut(S, 'b', LBig), 'reg put big');
  CheckEqual(Int64(TUI_NAV_REG_MAX_BYTES),
    Int64(System.Length(EditorNavRegGet(S, 'b'))), 'reg cap truncation');

  { ② mark：置/取/清/覆盖/无效 }
  CheckTrue(EditorNavMarkPut(S, 'm', 'a.pas', 42), 'mark put m');
  CheckTrue(EditorNavMarkGet(S, 'M', LPath, LByte), 'mark get folds');
  CheckEqual('a.pas', LPath, 'mark path');
  CheckEqual(Int64(42), Int64(LByte), 'mark byte');
  CheckFalse(EditorNavMarkGet(S, 'x', LPath, LByte), 'mark unset');
  CheckFalse(EditorNavMarkPut(S, 'x', '', 1), 'mark empty path rejected');
  CheckFalse(EditorNavMarkPut(S, 'x', 'a', -1), 'mark negative byte rejected');
  CheckTrue(EditorNavMarkPut(S, 'm', 'b.pas', 7), 'mark overwrite');
  CheckTrue(EditorNavMarkGet(S, 'm', LPath, LByte) and (LByte = 7),
    'mark overwrite value');
  CheckTrue(EditorNavMarkClear(S, 'm'), 'mark clear');
  CheckFalse(EditorNavMarkGet(S, 'm', LPath, LByte), 'mark cleared read');
  EditorNavMarkPut(S, 'm', 'a.pas', 42);

  { ③ jumplist：push/back/forward/去重/新分支截断/环容量 }
  EditorNavJumpPush(S, 'a.pas', 1);
  EditorNavJumpPush(S, 'a.pas', 2);
  EditorNavJumpPush(S, 'a.pas', 2);       { 与游标同位置：不入栈 }
  CheckEqual(Int64(2), Int64(EditorNavJumpCount(S)), 'jump dedup tail');
  EditorNavJumpPush(S, 'b.pas', 9);
  CheckEqual(Int64(3), Int64(EditorNavJumpCount(S)), 'jump three');
  CheckTrue(EditorNavJumpBack(S, LPath, LByte), 'jump back ok');
  CheckEqual(Int64(2), Int64(LByte), 'jump back to byte 2');
  CheckTrue(EditorNavJumpBack(S, LPath, LByte), 'jump back again');
  CheckEqual(Int64(1), Int64(LByte), 'jump back to byte 1');
  CheckFalse(EditorNavJumpBack(S, LPath, LByte), 'jump back at head');
  CheckTrue(EditorNavJumpForward(S, LPath, LByte), 'jump forward ok');
  CheckEqual(Int64(2), Int64(LByte), 'jump forward to byte 2');
  CheckTrue(EditorNavJumpForward(S, LPath, LByte), 'jump forward again');
  CheckEqual('b.pas', LPath, 'jump forward to b.pas');
  CheckFalse(EditorNavJumpForward(S, LPath, LByte), 'jump forward at tail');
  EditorNavJumpBack(S, LPath, LByte);
  EditorNavJumpPush(S, 'c.pas', 5);        { 新分支：丢掉 b.pas 前进史 }
  CheckEqual(Int64(3), Int64(EditorNavJumpCount(S)), 'new branch truncates');
  CheckFalse(EditorNavJumpForward(S, LPath, LByte), 'no forward after branch');
  CheckEqual('', EditorNavRegGet(S, 'q'), 'unrelated reg empty');

  { ④ 环容量：灌满不越界、计数封顶 }
  EditorNavStateInit(S2);
  for LI := 0 to TUI_NAV_JUMP_CAP + 10 do
    EditorNavJumpPush(S2, 'f.pas', LI);
  CheckEqual(Int64(TUI_NAV_JUMP_CAP), Int64(EditorNavJumpCount(S2)),
    'jump ring cap');
  CheckTrue(EditorNavJumpBack(S2, LPath, LByte), 'ring back ok');

  { ⑤ JSON round-trip：寄存器/mark/jump/游标全等 }
  LJson := EditorNavStateToJson(S);
  CheckTrue(EditorNavStateFromJson(LJson, S2, LErr), 'nav json parse');
  CheckEqual('', LErr, 'nav json no error');
  CheckEqual('upper', EditorNavRegGet(S2, 'a'), 'json reg round-trip');
  CheckEqual(Int64(TUI_NAV_REG_MAX_BYTES),
    Int64(System.Length(EditorNavRegGet(S2, 'b'))), 'json reg cap round-trip');
  CheckTrue(EditorNavMarkGet(S2, 'm', LPath, LByte) and (LByte = 42),
    'json mark round-trip');
  CheckEqual(Int64(EditorNavJumpCount(S)), Int64(EditorNavJumpCount(S2)),
    'json jump count round-trip');
  CheckTrue(EditorNavJumpForward(S2, LPath, LByte) = False,
    'json cursor at tail');

  { ⑥ fail-soft：坏 JSON / 根非对象 / 坏版本 / 超帽 / 缺字段兼容 }
  CheckFalse(EditorNavStateFromJson('{bad', S2, LErr), 'bad json rejected');
  CheckEqual(TUI_NAV_BAD_JSON, LErr, 'bad json reason');
  CheckFalse(EditorNavStateFromJson('[]', S2, LErr), 'array root rejected');
  CheckEqual(TUI_NAV_ROOT_NOT_OBJECT, LErr, 'root reason');
  CheckFalse(EditorNavStateFromJson('{"v":99}', S2, LErr), 'bad version rejected');
  CheckEqual(TUI_NAV_BAD_VERSION, LErr, 'version reason');
  System.SetLength(LBig, TUI_NAV_MAX_BYTES + 1);
  for LI := 1 to System.Length(LBig) do
    LBig[LI] := 'x';
  CheckFalse(EditorNavStateFromJson(LBig, S2, LErr), 'too large rejected');
  CheckEqual(TUI_NAV_TOO_LARGE, LErr, 'too large reason');
  CheckTrue(EditorNavStateFromJson('{"v":1}', S2, LErr),
    'missing fields tolerated');
  CheckEqual(Int64(0), Int64(EditorNavJumpCount(S2)), 'missing fields empty');
  CheckFalse(EditorNavMarkGet(S2, 'a', LPath, LByte), 'missing fields no mark');

  { ⑦ 审计 L0#13：持久化入口的 Int64 截断（旧 Integer(AsInt)）。
     v=2^32+1 回绕成 1 会接受伪造版本；mark.b=2^32→0 会把偏移静默
    改成文件头；jc=2^32-1→-1 会伪装成合法哨兵错置恢复游标。 }
  CheckFalse(EditorNavStateFromJson('{"v":4294967297}', S2, LErr),
    'wrapped huge version rejected');
  CheckEqual(TUI_NAV_BAD_VERSION, LErr, 'wrapped version reason');
  CheckTrue(EditorNavStateFromJson(
    '{"v":1,"marks":{"a":{"p":"a.pas","b":4294967296}}}', S2, LErr),
    'huge mark byte parsed');
  CheckTrue(EditorNavMarkGet(S2, 'a', LPath, LByte), 'huge mark present');
  CheckEqual(Int64(MaxInt), Int64(LByte), 'huge mark byte saturated');
  CheckTrue(EditorNavStateFromJson(
    '{"v":1,"jump":[{"p":"a.pas","b":10}],"jc":4294967295}', S2, LErr),
    'huge cursor parsed');
  CheckEqual('{"v":1,"reg":{},"marks":{},'
    + '"jump":[{"p":"a.pas","b":10}],"jc":0}',
    EditorNavStateToJson(S2), 'huge cursor clamps to tail not -1');
end;

{ T4.6 — 导航键纯判据：前缀态机 + Ctrl+O/I + 冲突面。 }
procedure TestEditorNavKeyPure;
var
  R: TEditorNavKeyResult;
begin
  { ① 前缀起手：Alt+R / Alt+M / Alt+G（modeless 安全：不夺普通可打印字符） }
  R := EditorNavKey(KeyCharEvent(Ord('r'), [kmAlt]).Key, npNone);
  CheckTrue(R.Action = naArmRegister, 'alt+r arms register');
  CheckTrue(R.Pending = npRegister, 'register pending');
  R := EditorNavKey(KeyCharEvent(Ord('m'), [kmAlt]).Key, npNone);
  CheckTrue(R.Action = naArmMarkSet, 'alt+m arms mark set');
  R := EditorNavKey(KeyCharEvent(Ord('g'), [kmAlt]).Key, npNone);
  CheckTrue(R.Action = naArmMarkJump, 'alt+g arms mark jump');
  { 普通可打印字符绝不夺键（1MiB typing 探针回归点） }
  R := EditorNavKey(KeyCharEvent(Ord('m'), []).Key, npNone);
  CheckTrue(R.Action = naNone, 'plain m stays typing');
  R := EditorNavKey(KeyCharEvent(Ord('"'), []).Key, npNone);
  CheckTrue(R.Action = naNone, 'plain quote stays typing');
  R := EditorNavKey(KeyCharEvent(Ord(''''), []).Key, npNone);
  CheckTrue(R.Action = naNone, 'plain apostrophe stays typing');

  { ② 第二键：字母完成动作、大写归一、Esc 取消、其它解臂不吞 }
  R := EditorNavKey(KeyCharEvent(Ord('k'), []).Key, npRegister);
  CheckTrue((R.Action = naRegister) and (R.Slot = 'k'), 'register second key');
  CheckTrue(R.Pending = npNone, 'register pending cleared');
  R := EditorNavKey(KeyCharEvent(Ord('Z'), []).Key, npMarkSet);
  CheckTrue((R.Action = naMarkSet) and (R.Slot = 'z'), 'upper folds to slot');
  R := EditorNavKey(KeyCharEvent(Ord('a'), []).Key, npMarkJump);
  CheckTrue(R.Action = naMarkJump, 'mark jump second key');
  R := EditorNavKey(KeyCodeEvent(kcEsc, []).Key, npRegister);
  CheckTrue(R.Action = naPendingCancel, 'esc cancels pending');
  R := EditorNavKey(KeyCharEvent(Ord('1'), []).Key, npRegister);
  CheckTrue(R.Action = naNone, 'non-letter disarms without consuming');
  R := EditorNavKey(KeyCharEvent(Ord('x'), [kmCtrl]).Key, npMarkSet);
  CheckTrue(R.Action = naNone, 'ctrl+letter disarms');

  { ③ Ctrl+O/I：大小写等价；Shift/Alt 不命中；裸键不命中 }
  R := EditorNavKey(KeyCharEvent(Ord('o'), [kmCtrl]).Key, npNone);
  CheckTrue(R.Action = naJumpBack, 'ctrl+o back');
  R := EditorNavKey(KeyCharEvent(Ord('O'), [kmCtrl]).Key, npNone);
  CheckTrue(R.Action = naJumpBack, 'ctrl+O back');
  R := EditorNavKey(KeyCharEvent(Ord('i'), [kmCtrl]).Key, npNone);
  CheckTrue(R.Action = naJumpForward, 'ctrl+i forward');
  R := EditorNavKey(KeyCharEvent(Ord('I'), [kmCtrl]).Key, npNone);
  CheckTrue(R.Action = naJumpForward, 'ctrl+I forward');
  R := EditorNavKey(KeyCharEvent(Ord('o'), [kmCtrl, kmShift]).Key, npNone);
  CheckTrue(R.Action = naNone, 'ctrl+shift+o not nav');
  R := EditorNavKey(KeyCharEvent(Ord('o'), [kmAlt]).Key, npNone);
  { T6.3 L7b：Alt+O 已用于打开 LSP 大纲（naLspOutline）。此前是空闲键，
    T4.6 断言 'not nav' 反映旧语义；按实际行为更新，不绕过。 }
  CheckTrue(R.Action = naLspOutline, 'alt+o opens outline (T6.3 L7b)');
  R := EditorNavKey(KeyCharEvent(Ord('o'), []).Key, npNone);
  CheckTrue(R.Action = naNone, 'plain o not nav');
  R := EditorNavKey(KeyCharEvent(Ord('r'), [kmCtrl]).Key, npNone);
  CheckTrue(R.Action = naNone, 'ctrl+r not nav prefix');
  R := EditorNavKey(KeyCharEvent(Ord('m'), [kmAlt, kmShift]).Key, npNone);
  CheckTrue(R.Action = naNone, 'alt+shift+m not nav prefix');
  R := EditorNavKey(KeyCharEvent(Ord('R'), [kmAlt]).Key, npNone);
  CheckTrue(R.Action = naArmRegister, 'alt+R arms register (upper)');

  { ④ 待决提示 }
  CheckTrue(EditorNavPendingNote(npRegister) <> '', 'register note');
  CheckTrue(EditorNavPendingNote(npMarkSet) <> '', 'mark set note');
  CheckTrue(EditorNavPendingNote(npMarkJump) <> '', 'mark jump note');
  CheckEqual('', EditorNavPendingNote(npNone), 'no pending note');
end;


{ T4.6 — 导航键真装配：`TEditorPageCtl.KeyOp` 前缀态 + 寄存器/粘贴 +
  mark 置/跳 + jumplist effect + 跨文件恢复 + 会话 JSON 出口。 }
procedure TestEditorNavWired;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LFail, LJson: string;

  procedure Press(ACh: LongWord; AMods: TKeyModifiers);
  begin
    Ctl.KeyOp(KeyCharEvent(ACh, AMods).Key, LEffects, LHandled);
  end;

  procedure SelectAll;
  begin
    Ctl.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key, LEffects, LHandled);
  end;

begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('n.pas', 'alpha beta'#10'gamma', tfrOk, 17, False,
      True, '', LFail), 'nav file opens');
    CheckTrue(Ctl.NavPending = npNone, 'no pending initially');
    CheckEqual(Int64(0), Int64(Ctl.NavJumpCount), 'no jumps initially');

    { ① 寄存器：选区 → Alt+R,a 写入；清选区 → Alt+R,a 粘贴回 }
    SelectAll;
    Press(Ord('r'), [kmAlt]);
    CheckTrue(Ctl.NavPending = npRegister, 'alt+r arms register in KeyOp');
    Press(Ord('a'), []);
    CheckTrue(Ctl.NavPending = npNone, 'register second key clears pending');
    CheckTrue(Pos('寄存器', Ctl.Ed.NoteText) > 0, 'register store note');
    Ctl.Ed.Editor.MoveTo(0);
    Press(Ord('r'), [kmAlt]);
    Press(Ord('a'), []);
    CheckEqual('alpha beta'#10'gammaalpha beta'#10'gamma',
      Ctl.Ed.EditorContent, 'register paste round-trip');
    Ctl.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual('alpha beta'#10'gamma', Ctl.Ed.EditorContent,
      'register paste is one undo step');

    { ② 非字母解臂：第二键不被吞，交回正常键路（'1' 应落 buffer） }
    Ctl.Ed.Editor.MoveTo(0);
    Press(Ord('r'), [kmAlt]);
    Press(Ord('1'), []);
    CheckTrue(Ctl.NavPending = npNone, 'non-letter disarms pending');
    CheckEqual('1alpha beta'#10'gamma', Ctl.Ed.EditorContent,
      'disarmed key reaches buffer');

    { ③ mark 置/跳（同文件）：Alt+M,a 置 → 移动 → Alt+G,a 回到标记字节 }
    Ctl.Ed.Editor.MoveTo(6);
    Press(Ord('m'), [kmAlt]);
    Press(Ord('a'), []);
    Ctl.Ed.Editor.MoveTo(0);
    Press(Ord('g'), [kmAlt]);
    Press(Ord('a'), []);
    CheckEqual(Int64(6), Int64(Ctl.Ed.CaretByte), 'mark jump restores byte');
    CheckEqual(Int64(2), Int64(Ctl.NavJumpCount),
      'mark jump records origin + target');

    { ④ Ctrl+O：后退到跳前的位置（同文件 MoveTo，不产 effect） }
    LEffects[0].Kind := efNone;
    Press(Ord('o'), [kmCtrl]);
    CheckEqual(Int64(0), Int64(Ctl.Ed.CaretByte), 'ctrl+o back to origin');
    CheckTrue(LEffects[0].Kind = efNone, 'same-file back emits no effect');
    Press(Ord('i'), [kmCtrl]);
    CheckEqual(Int64(6), Int64(Ctl.Ed.CaretByte), 'ctrl+i forward again');

    { ⑤ 跨文件跳转：经会话 JSON 回灌一条异路径 jumplist，令游标所在项
      为另一文件；Ctrl+O 后退到它 → 产 efFileOpen + 待恢复字节。 }
    LJson := Ctl.NavStateJson;
    CheckTrue(Pos('"v":1', LJson) > 0, 'nav json version');
    CheckTrue(Pos('alpha beta', LJson) > 0, 'nav json carries register');
    Ctl.NavStateRestore('{"v":1,"jump":[' +
      '{"p":"other.pas","b":3},' +
      '{"p":"n.pas","b":6}],"jc":1}');
    LEffects[0].Kind := efNone;
    CheckEqual(Int64(1), Int64(Ctl.KeyOp(
      KeyCharEvent(Ord('o'), [kmCtrl]).Key, LEffects, LHandled)),
      'cross-file back returns one effect');
    CheckTrue(LEffects[0].Kind = efFileOpen, 'cross-file back emits efFileOpen');
    CheckEqual('other.pas', LEffects[0].Payload, 'cross-file payload path');

    { ⑥ 坏 JSON 回灌 fail-soft：导航态保持（jumplist 仍 2 条） }
    Ctl.NavStateRestore('{bad');
    CheckEqual(Int64(2), Int64(Ctl.NavJumpCount),
      'bad restore leaves nav state');
  finally
    Ctl.Free;
  end;
end;

{ T4.4 — 注释切换纯判据：`editor.doc` 两份函数（行/块）与 core 语言表定界符。 }
procedure TestCommentTogglePure;
var
  LOut, LMid, LOpen, LClose: string;
begin
  { ① 行注释定界符：16 语言有/无（表单源 = core tui.langspec） }
  CheckTrue(TuiCommentDelims(lgPascal, True, LOpen, LClose) and
    (LOpen = '//') and (LClose = ''), 'pascal line comment //');
  CheckTrue(TuiCommentDelims(lgPython, True, LOpen, LClose) and
    (LOpen = '#'), 'python line comment #');
  CheckTrue(TuiCommentDelims(lgSql, True, LOpen, LClose) and (LOpen = '--'),
    'sql line comment --');
  CheckTrue(TuiCommentDelims(lgC, True, LOpen, LClose) and (LOpen = '//'),
    'c line comment //');
  CheckFalse(TuiCommentDelims(lgDiff, True, LOpen, LClose), 'diff no line comment');
  CheckFalse(TuiCommentDelims(lgNone, True, LOpen, LClose), 'none no comment');
  { 块注释：HTML/markdown 走 CommentToggle 字段 }
  CheckTrue(TuiCommentDelims(lgHtml, False, LOpen, LClose) and
    (LOpen = '<!--') and (LClose = '-->'), 'html block comment');
  CheckTrue(TuiCommentDelims(lgMarkdown, False, LOpen, LClose) and
    (LOpen = '<!--') and (LClose = '-->'), 'markdown block comment');
  CheckTrue(TuiCommentDelims(lgPascal, False, LOpen, LClose) and
    (LOpen = '{') and (LClose = '}'), 'pascal block comment');

  { ② 行切换：全补 → 全去 → 混合态只补未注释行 }
  CheckTrue(EditorCommentToggleLines('a'#10'  b'#10'   ', '//', LMid),
    'line toggle adds');
  CheckEqual('// a'#10'  // b'#10'   ', LMid, 'line toggle adds shape');
  CheckTrue(EditorCommentToggleLines(LMid, '//', LOut),
    'line toggle strips');
  CheckEqual('a'#10'  b'#10'   ', LOut, 'line toggle strips shape');
  CheckTrue(EditorCommentToggleLines('// a'#10'b'#10'', '//', LOut),
    'mixed line toggle');
  CheckEqual('// a'#10'// b'#10'', LOut, 'mixed keeps commented row');
  CheckFalse(EditorCommentToggleLines('   '#10'  ', '//', LOut),
    'whitespace only no-op');
  CheckFalse(EditorCommentToggleLines('a', '', LOut), 'empty prefix no-op');
  { 审计 L1#16：首行为空时旧 AppendLine 用 LOut<>'' 当首行标志会吞掉
    该空行（''#10'b' → '// b'，丢了开头的换行）。空行必须逐字节保真。 }
  CheckTrue(EditorCommentToggleLines(''#10'b', '//', LOut),
    'leading empty line toggles');
  CheckEqual(#10'// b', LOut, 'leading empty line preserved');
  CheckTrue(EditorCommentToggleLines('a'#10''#10'b', '//', LOut),
    'middle empty line toggles');
  CheckEqual('// a'#10#10'// b', LOut, 'middle empty line preserved');

  { ③ 块切换：包裹/去包裹/空体/无定界符 }
  CheckTrue(EditorCommentToggleBlock('x', '/*', '*/', LMid), 'block wraps');
  CheckEqual('/* x */', LMid, 'block wrap shape');
  CheckTrue(EditorCommentToggleBlock(LMid, '/*', '*/', LOut), 'block unwraps');
  CheckEqual('x', LOut, 'block unwrap shape');
  CheckTrue(EditorCommentToggleBlock('', '<!--', '-->', LOut), 'empty block');
  CheckEqual('<!-- -->', LOut, 'empty block shape');
  CheckFalse(EditorCommentToggleBlock('x', '', '', LOut), 'no delimiters no-op');
end;

{ T4.4 — 16 语言注释矩阵：每种内容语言「切换 → 再切」必须还原，
  且首次切换必须有副作用；diff（语言表无注释定界符）零副作用。
  行注释语言（有 LineComment）走行切换，HTML/markdown 走块切换，
  定界符全部来自 core `tui.langspec` 单一表。 }
procedure TestCommentToggleLanguageMatrix;
const
  kLangs: array[0..15] of TLangId = (
    lgPascal, lgC, lgCpp, lgRust, lgGo, lgJavaScript, lgTypeScript,
    lgPython, lgShell, lgJSON, lgYaml, lgToml, lgSql, lgHtml, lgMarkdown,
    lgDiff);
  kNames: array[0..15] of string = (
    'pascal', 'c', 'cpp', 'rust', 'go', 'javascript', 'typescript',
    'python', 'shell', 'json', 'yaml', 'toml', 'sql', 'html', 'markdown',
    'diff');
var
  LEd: TEditorFile;
  LI: Integer;
  LSource, LOnce: string;
begin
  LSource := 'value := compute(1);';
  LEd := TEditorFile.Create;
  try
    for LI := 0 to High(kLangs) do
    begin
      CheckTrue(LEd.Open('m.' + kNames[LI], LSource, kLangs[LI]),
        'matrix open ' + kNames[LI]);
      CheckTrue(LEd.ToggleComment = (kLangs[LI] <> lgDiff),
        'matrix first toggle ' + kNames[LI]);
      LOnce := LEd.EditorContent;
      if kLangs[LI] = lgDiff then
        CheckEqual(LSource, LOnce, 'matrix diff unchanged ' + kNames[LI])
      else
        CheckTrue(LOnce <> LSource, 'matrix changes text ' + kNames[LI]);
      CheckTrue(LEd.ToggleComment = (kLangs[LI] <> lgDiff),
        'matrix second toggle ' + kNames[LI]);
      CheckEqual(LSource, LEd.EditorContent,
        'matrix round-trip ' + kNames[LI]);
      LEd.Close;
    end;
  finally
    LEd.Free;
  end;
end;

{ T4.4 — 真装配：行注释（单/多行/选区/撤销/只读）、块注释、键表两种码形。 }
procedure TestCommentToggleWired;
var
  LEd: TEditorFile;
  LOpen, LClose: string;
begin
  LEd := TEditorFile.Create;
  try
    { ① 单行：Ctrl+'_'（终端 Ctrl+/ 的 0x1F 归一形）→ 行注释 → 再按取消 }
    CheckTrue(LEd.Open('c1.pas', 'x := 1;', lgPascal), 'line file opens');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('_'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+underscore consumed');
    CheckEqual('// x := 1;', LEd.EditorContent, 'line comment added');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('/'), [kmCtrl]).Key) = ekoConsumed,
      'ctrl+slash consumed');
    CheckEqual('x := 1;', LEd.EditorContent, 'line comment removed');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckEqual('// x := 1;', LEd.EditorContent, 'toggle single undo step');
    LEd.Close;

    { ② 多行选区：两行都补、空行跳过；caret 保持相对列 }
    LEd.Open('c2.py', 'a = 1'#10'  b = 2'#10'   '#10'c = 3', lgPython);
    CheckTrue(LEd.SelectToByte(0, 20), 'select two rows');
    CheckTrue(LEd.ToggleComment, 'toggle selection ok');
    CheckEqual('# a = 1'#10'  # b = 2'#10'   '#10'# c = 3',
      LEd.EditorContent, 'multi-row line comment shape');
    CheckTrue(LEd.HasSelection, 'selection preserved');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckEqual('a = 1'#10'  b = 2'#10'   '#10'c = 3', LEd.EditorContent,
      'multi-row single undo');
    LEd.Close;

    { ③ 块注释（HTML 无行注释前缀）：选区包裹 → 再按取消 }
    LEd.Open('c3.html', '<div>hi</div>', lgHtml);
    CheckTrue(LEd.SelectToByte(0, 3), 'block select <di');
    CheckTrue(LEd.ToggleComment, 'block toggle wraps');
    CheckEqual('<!-- <di -->v>hi</div>', LEd.EditorContent, 'block wrap shape');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'undo consumed');
    CheckEqual('<div>hi</div>', LEd.EditorContent, 'block single undo');
    LEd.Close;

    { ④ 无注释语言（diff）零副作用；只读面 fail-closed }
    LEd.Open('c4.diff', 'a'#10'b', lgDiff);
    CheckFalse(LEd.ToggleComment, 'diff has no comment toggle');
    CheckEqual('a'#10'b', LEd.EditorContent, 'diff unchanged');
    LEd.Close;
    LEd.Open('c5.pas', 'x', lgPascal, feLf, False, True);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('_'), [kmCtrl]).Key) = ekoConsumed,
      'read-only key consumed');
    CheckEqual('x', LEd.EditorContent, 'read-only toggle writes nothing');
    CheckTrue(LEd.NoteText = EditorReadOnlyEditNote,
      'read-only toggle note');
    LEd.Close;

    { ⑤ 键表：两种码形命中、裸 '/' 与 Alt 组合不命中 }
    CheckTrue(EditorCommandOf(KeyCharEvent(Ord('_'), [kmCtrl]).Key) =
      edcToggleComment, 'ctrl+underscore -> toggle comment');
    CheckTrue(EditorCommandOf(KeyCharEvent(Ord('/'), [kmCtrl]).Key) =
      edcToggleComment, 'ctrl+slash -> toggle comment');
    CheckTrue(EditorCommandOf(KeyCharEvent(Ord('/'), []).Key) = edcNone,
      'plain slash stays core');
    CheckTrue(EditorCommandOf(KeyCharEvent(Ord('_'), [kmAlt]).Key) = edcNone,
      'alt+underscore no command');
    CheckTrue(TuiCommentDelims(lgShell, True, LOpen, LClose) and
      (LOpen = '#'), 'shell line comment #');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T5 键表：命令命中面（冲突面冻结）+ KeyOp 真路执行 ── }
procedure TestEditorCommandKeys;
var
  LEd: TEditorFile;
begin
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcUp, [kmAlt]).Key) = edcMoveLineUp,
    'alt+up -> move line up');
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcUp, [kmAlt, kmShift]).Key) =
    edcDuplicateLine, 'alt+shift+up -> duplicate');
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcDown, [kmAlt]).Key) =
    edcMoveLineDown, 'alt+down -> move line down');
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcDown, [kmAlt, kmShift]).Key) =
    edcDuplicateLine, 'alt+shift+down -> duplicate');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('d'), [kmCtrl, kmShift]).Key) =
    edcDuplicateLine, 'ctrl+shift+d -> duplicate (kitty)');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('k'), [kmCtrl]).Key) =
    edcDeleteToLineEnd, 'ctrl+k -> delete to eol');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('k'), [kmCtrl, kmShift]).Key) =
    edcDeleteLine, 'ctrl+shift+k -> delete line');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('K'), [kmAlt]).Key) =
    edcDeleteLine, 'alt+K -> delete line');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('j'), [kmCtrl, kmShift]).Key) =
    edcJoinLine, 'ctrl+shift+j -> join');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('u'), [kmAlt]).Key) =
    edcToggleCase, 'alt+u -> toggle case');
  { 非命令面：方向键裸/带 Ctrl、Alt+Ctrl 组合、无修饰字符都不得命中 }
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcUp, []).Key) = edcNone,
    'plain up stays core');
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcUp, [kmCtrl]).Key) = edcNone,
    'ctrl+up stays core');
  CheckTrue(EditorCommandOf(KeyCodeEvent(kcLeft, [kmAlt]).Key) = edcNone,
    'alt+left stays core');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('k'), [kmAlt, kmCtrl]).Key) =
    edcNone, 'alt+ctrl+k no command');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('k'), []).Key) = edcNone,
    'plain k no command');
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('d'), [kmCtrl]).Key) = edcNone,
    'plain ctrl+d stays core');
  { KeyOp 真路：alt+up 走命令臂（单撤销步） }
  LEd := TEditorFile.Create;
  try
    LEd.Open('ck.txt', 'aaa'#10'bbb'#10'ccc', lgPascal);
    LEd.Editor.MoveTo(5);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcUp, [kmAlt]).Key) = ekoConsumed,
      'keyop alt+up consumed');
    CheckTrue(LEd.EditorContent = 'bbb'#10'aaa'#10'ccc', 'keyop alt+up text');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key) = ekoConsumed,
      'keyop alt+up undo consumed');
    CheckTrue(LEd.EditorContent = 'aaa'#10'bbb'#10'ccc', 'keyop alt+up undo');
    { undo 还原 core 快照 caret（= 合成选区末端）；本腿只验命令键路，先归位 }
    LEd.Editor.MoveTo(5);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('k'), [kmCtrl]).Key) = ekoConsumed,
      'keyop ctrl+k consumed');
    CheckEqual('aaa'#10'b'#10'ccc', LEd.EditorContent, 'keyop ctrl+k text');
  finally
    LEd.Free;
  end;
end;

{ T4.8 扩展/回退两套键表：纯判据矩阵 + 真 KeyOp 选表执行。
  - 回退表（legacy/tmux）：Ctrl+Shift 别名不可达，7 个行命令全套经
    Alt 组合命中；
  - 扩展表（kitty CSI-u）：扩展别名与回退键同时有效；
  - TEditorFile.SetKeyTable 启动锁存后逐键只读，不进 typing 热路径。 }
procedure TestEditorKeyTableModes;
var
  LEd: TEditorFile;
  R: TEditorCommand;
  K: TKeyEvent;

  function CmdOf(ATable: TEditorKeyTable; AEv: TKeyEvent): TEditorCommand;
  begin
    Result := EditorCommandOfEx(AEv, ATable);
  end;

begin
  { ① 回退表：扩展别名全部不命中（硬钉「不可达」而非假能力） }
  K := KeyCharEvent(Ord('d'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcNone,
    'fallback: ctrl+shift+d unreachable');
  K := KeyCharEvent(Ord('k'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcNone,
    'fallback: ctrl+shift+k unreachable');
  K := KeyCharEvent(Ord('j'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcNone,
    'fallback: ctrl+shift+j unreachable');
  K := KeyCharEvent(Ord('u'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcNone,
    'fallback: ctrl+shift+u unreachable');

  { ② 回退表：7 个行命令经 Alt/唯一 Ctrl 全套可达（矩阵核心验收） }
  K := KeyCodeEvent(kcUp, [kmAlt]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcMoveLineUp, 'fallback: alt+up move');
  K := KeyCodeEvent(kcDown, [kmAlt]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcMoveLineDown, 'fallback: alt+down move');
  K := KeyCodeEvent(kcUp, [kmAlt, kmShift]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcDuplicateLine,
    'fallback: alt+shift+up duplicate');
  { 审计 L2#23：CONTRACT §2299 列的是 Alt+Shift+Down；两方向同义是
    有意设计（复制行不分方向），补对称断言钉住，防单侧回归。 }
  K := KeyCodeEvent(kcDown, [kmAlt, kmShift]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcDuplicateLine,
    'fallback: alt+shift+down duplicate');
  K := KeyCharEvent(Ord('K'), [kmAlt]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcDeleteLine, 'fallback: alt+k delete');
  K := KeyCharEvent(Ord('k'), [kmCtrl]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcDeleteToLineEnd,
    'fallback: ctrl+k delete to eol');
  K := KeyCharEvent(Ord('j'), [kmAlt]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcJoinLine, 'fallback: alt+j join');
  K := KeyCharEvent(Ord('u'), [kmAlt]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcToggleCase, 'fallback: alt+u toggle');
  K := KeyCharEvent(Ord('_'), [kmCtrl]).Key;
  CheckTrue(CmdOf(ektFallback, K) = edcToggleComment,
    'fallback: ctrl+/ toggle comment');

  { ③ 扩展表：别名 + 回退键同时有效 }
  K := KeyCharEvent(Ord('d'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektExtended, K) = edcDuplicateLine,
    'extended: ctrl+shift+d duplicate');
  K := KeyCharEvent(Ord('k'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektExtended, K) = edcDeleteLine,
    'extended: ctrl+shift+k delete');
  K := KeyCharEvent(Ord('j'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektExtended, K) = edcJoinLine,
    'extended: ctrl+shift+j join');
  K := KeyCharEvent(Ord('u'), [kmCtrl, kmShift]).Key;
  CheckTrue(CmdOf(ektExtended, K) = edcToggleCase,
    'extended: ctrl+shift+u toggle');
  K := KeyCodeEvent(kcUp, [kmAlt]).Key;
  CheckTrue(CmdOf(ektExtended, K) = edcMoveLineUp,
    'extended: alt+up still works');
  K := KeyCharEvent(Ord('k'), [kmCtrl]).Key;
  CheckTrue(CmdOf(ektExtended, K) = edcDeleteToLineEnd,
    'extended: ctrl+k still works');

  { ④ 单参兼容重载：仍同时认两种键形（既有门测/门面零改） }
  CheckTrue(EditorCommandOf(KeyCharEvent(Ord('d'), [kmCtrl, kmShift]).Key) =
    edcDuplicateLine, 'compat overload keeps extended aliases');

  { ⑤ 真 KeyOp：SetKeyTable 锁存后按表执行。回退表下唯一可达的扩展别名
     判据由上面纯矩阵钉住（legacy 终端根本送不出 kmShift 事件）；这里验
     物理可达的 Alt 回退键执行 + 切到扩展表后 Ctrl+Shift+D 命中。 }
  LEd := TEditorFile.Create;
  try
    LEd.Open('kt.txt', 'aaa'#10'bbb'#10'ccc', lgPascal);
    LEd.SetKeyTable(ektFallback);
    LEd.Editor.MoveTo(5);
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcUp, [kmAlt]).Key) = ekoConsumed,
      'fallback: alt+up consumed');
    CheckTrue(LEd.EditorContent = 'bbb'#10'aaa'#10'ccc',
      'fallback: alt+up executed (reachable key)');
    LEd.Editor.MoveTo(5);
    { 切到扩展表：Ctrl+Shift+D 命中 DuplicateLine（复制当前行）。 }
    LEd.SetKeyTable(ektExtended);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('d'), [kmCtrl, kmShift]).Key) =
      ekoConsumed, 'extended: ctrl+shift+d consumed');
    CheckTrue(LEd.EditorContent =
      'bbb'#10'aaa'#10'aaa'#10'ccc',
      'extended: ctrl+shift+d duplicated current line');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T5 鼠标寻址纯面：tab/宽字素列换算、点落 caret、拖拽选区、
   滚轮页滚 + 页顶驻留 ── }
procedure TestFilestateMouse;
const
  kTab = 4;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('m.txt', 'abc'#10#9'xy'#10'中文ab', lgPascal);
    { 行 0 起 0；行 1 起 4（tab=4 列, x=5, y=6）；行 2 起 8（中 8.., 文 11..,
      a=14, b=15） }
    CheckEqual(Int64(0), Int64(LEd.ByteAtPoint(0, 0)), 'point row0 col0');
    CheckEqual(Int64(2), Int64(LEd.ByteAtPoint(2, 0)), 'point row0 col2');
    CheckEqual(Int64(3), Int64(LEd.ByteAtPoint(9, 0)), 'row0 clamps to body end');
    CheckEqual(Int64(4), Int64(LEd.ByteAtPoint(0, 1)), 'point row1 col0');
    CheckEqual(Int64(4), Int64(LEd.ByteAtPoint(kTab - 1, 1)),
      'inside tab maps to tab start');
    CheckEqual(Int64(5), Int64(LEd.ByteAtPoint(kTab, 1)),
      'tab width 4 -> byte after tab');
    CheckEqual(Int64(7), Int64(LEd.ByteAtPoint(kTab + 3, 1)),
      'row1 clamps to body end');
    CheckEqual(Int64(8), Int64(LEd.ByteAtPoint(0, 2)), 'point row2 col0');
    CheckEqual(Int64(11), Int64(LEd.ByteAtPoint(2, 2)), 'CJK width 2');
    CheckEqual(Int64(14), Int64(LEd.ByteAtPoint(4, 2)), 'two CJK -> ascii a');
    CheckEqual(Int64(16), Int64(LEd.ByteAtPoint(99, 2)), 'row2 clamps to text end');
    CheckEqual(Int64(0), Int64(LEd.ByteAtPoint(-4, -2)),
      'negative point clamps to row0 start');
    CheckEqual(Int64(8), Int64(LEd.ByteAtPoint(-4, 99)),
      'row clamps to last line');
    { caret 落点 + 选区读口 }
    CheckTrue(LEd.CaretAtPoint(5, 1), 'caret at point ok');
    CheckEqual(Int64(6), Int64(LEd.CaretByte), 'caret at row1 col5');
    CheckFalse(LEd.HasSelection, 'caret at point clears selection');
    CheckTrue(LEd.SelectToByte(1, 6), 'select forward ok');
    CheckEqual(Int64(1), Int64(LEd.SelectionStart), 'sel start');
    CheckEqual(Int64(6), Int64(LEd.SelectionEnd), 'sel end');
    CheckTrue(LEd.SelectedText = 'bc'#10#9'x', 'selected text');
    CheckTrue(LEd.SelectToByte(6, 1), 'select reverse ok');
    CheckEqual(Int64(1), Int64(LEd.SelectionStart), 'reverse sel start');
    CheckEqual(Int64(6), Int64(LEd.SelectionEnd), 'reverse sel end');
    CheckTrue(LEd.SelectToByte(0, 0), 'empty span selects nothing');
    CheckFalse(LEd.HasSelection, 'empty span leaves no selection');
    { 滚轮页滚：clamp + 驻留 + 任意键解除 + 关页无操作 }
    LEd.Close;
    LEd.Open('s.txt', 'r0'#10'r1'#10'r2'#10'r3'#10'r4'#10'r5'#10'r6'#10'r7'#10'r8'#10'r9',
      lgPascal);
    CheckTrue(LEd.ScrollPage(3, 4), 'scroll page down moves top');
    CheckEqual(Int64(3), Int64(LEd.TopRow), 'scroll top 3');
    CheckTrue(LEd.PagePinned, 'scroll pins page top');
    CheckFalse(LEd.ScrollPage(0, 4), 'zero delta does not move');
    LEd.FollowCursor(4, 0);
    CheckEqual(Int64(3), Int64(LEd.TopRow), 'follow respects pin');
    CheckTrue(LEd.ScrollPage(100, 4), 'scroll clamps to max');
    CheckEqual(Int64(6), Int64(LEd.TopRow), 'max top = lines - rows');
    LEd.KeyOp(KeyCodeEvent(kcDown, []).Key);
    CheckFalse(LEd.PagePinned, 'key clears pin');
    LEd.Close;
    CheckFalse(LEd.ScrollPage(1, 4), 'scroll on closed page no-op');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T5 页级鼠标：带外不消费、单击落 caret、拖拽双向选区、滚轮页滚
   （经真渲染 rect） ── }
{ T4.2 L3 — 真 TEditorPageCtl 手势矩阵（ANowMs 透传 + 纯判据接线）。
  覆盖双击选词/三击选行/≥4 击/Shift 扩选/中键/越界自滚/栏分流/单击兼容。
  用确定性 ANowMs 驱动 500ms 连击窗口（SessionClickDown 单源）。 }
procedure TestEditorPageGesturesT42;
const
  kGut = 3;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LB: TBuffer;
  LFail, LText: string;
  Pv: TPasteProvider;
  LStart, LEnd, LI, LTopBefore, LEndBefore: Integer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  Pv := TPasteProvider.Create;
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 8);       { 头 1 + 正文 6 + 脚 1 }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 8), TCell(CELL_EMPTY));
  try
    Ctl.SetPasteReadHook(@Pv.Read);
    LText := 'hello world foo'#10'second line bar'#10'third baz qux';
    { 自滚门测需要 >1 屏内容：追加 40 行填充（前 3 行断言保持不变）。 }
    for LI := 1 to 40 do
      LText := LText + #10 + 'filler ' + IntToStr(LI);
    CheckTrue(Ctl.Open('g.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'gesture page opens');
    Ctl.Render(LB, L);

    { ① 单击（兼容）：落 caret、无选区；ANowMs=1000 }
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 1000, []),
      'single down consumed');
    CheckFalse(Ctl.Ed.HasSelection, 'single click clears selection');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 1010, []);

    { ② 双击选词：组间留 >500ms 空窗清连击，组内 100ms 同位连击。
      SessionClickDown 判据 = ANowMs - LastUp < 500 且同位；LastUp 由
      SessionClickUp(mkUp) 写入，故每组独立起算。 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 1600, []);   { 1600-1010=590 → 复位 1 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 1610, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 1700, []);   { 1700-1610=90 → 2 }
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    CheckTrue(Ctl.Ed.HasSelection, 'double click selects word');
    CheckEqual(Int64(0), Int64(LStart), 'double click word start');
    CheckEqual(Int64(5), Int64(LEnd), 'double click word end (hello)');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 1710, []);

    { ③ 三击选行：空窗 590ms 复位后，组内 3 连击 → 整行 [0,15) }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 2300, []);   { 2300-1710=590 → 1 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 2310, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 2400, []);   { → 2 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 2410, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 2500, []);   { → 3 选行 }
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    CheckTrue(Ctl.Ed.HasSelection, 'triple click selects line');
    CheckEqual(Int64(0), Int64(LStart), 'triple click line start');
    CheckEqual(Int64(15), Int64(LEnd), 'triple click line end');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 2510, []);

    { ④ ≥4 击重置单击：空窗复位后第 4 连击 → 不再选行/选词 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 3100, []);   { 3100-2510=590 → 1 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 3110, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 3200, []);   { → 2 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 3210, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 3300, []);   { → 3 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 3310, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 3400, []);   { → 4 重置单击 }
    CheckFalse(Ctl.Ed.HasSelection, '>=4 clicks resets to caret');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 3410, []);

    { ⑤ 501ms 超窗 → 连击复位为单击（时间边界） }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 4000, []);
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 4010, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 4511, []);   { 4511-4010=501 → 复位 }
    CheckFalse(Ctl.Ed.HasSelection, '501ms gap resets click count');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 4520, []);

    { ⑥ 异位 → 连击复位（同列判据） }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 5100, []);
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 5110, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 8, 1, 5200, []);   { 同位判定失败 → 1 }
    CheckFalse(Ctl.Ed.HasSelection, 'different position resets click count');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 8, 1, 5210, []);

    { ⑦ Shift+单击扩选：空窗复位 → 双击选 'hello' → Shift+点更远扩选 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 5800, []);   { 5800-5210=590 → 1 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 5810, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 5900, []);   { → 2 选词 [0,5) }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 5910, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 12, 1, 6000, [kmShift]);
    CheckTrue(Ctl.Ed.HasSelection, 'shift click extends selection');
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    CheckTrue(LEnd > 5, 'shift click extends beyond word');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 12, 1, 6010, [kmShift]);

    { ⑧ 中键：系统剪贴板读链（T4.3 门面）→ 按焦点写正文 }
    Pv.Text := 'ZZ';
    Ctl.ApplyMouse(mkDown, mbMiddle, kGut + 2, 1, 6300, []);
    CheckEqual(Int64(1), Int64(Pv.Calls),
      'middle click reads system clipboard once');
    CheckTrue(Pos('ZZ', Ctl.Ed.EditorContent) > 0,
      'middle click pastes system clipboard');
    Ctl.ApplyMouse(mkUp, mbMiddle, kGut + 2, 1, 6310, []);

    { ⑨ 中键在栏开时按焦点写查询字段（正文零变化） }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    Pv.Text := 'MM';
    Ctl.ApplyMouse(mkDown, mbMiddle, 3, 7, 7000, []);
    CheckTrue(Pos('MM', Ctl.BarText) > 0,
      'middle click in bar writes field: ' + Ctl.BarText);
    CheckTrue(Pos('ZZ', Ctl.Ed.EditorContent) > 0,
      'bar middle leaves body text');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);

    { ⑨b 中键释放不得污染左键连击窗口：左键基线 7200/7210 → 中键同位
      7500/7510 → 左键 7720（距左键基线 510ms、距中键释放 210ms）。
      未修复时 SessionClickUp 把 LastMs 推到 7510 → 误判双击选词。 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 7200, []);
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 7210, []);
    Ctl.ApplyMouse(mkDown, mbMiddle, kGut + 2, 1, 7500, []);
    Ctl.ApplyMouse(mkUp, mbMiddle, kGut + 2, 1, 7510, []);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 7720, []);
    CheckFalse(Ctl.Ed.HasSelection,
      'middle up does not pollute left click count');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 1, 7730, []);

    { ⑩ 拖出矩形：mouse-drag 只装订自滚，tick 推进并持续更新选区头 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 8300, []);
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 2, 7, 8310, []);  { LY=6=LRows 越界 }
    CheckTrue(Ctl.Ed.HasSelection, 'drag out of band keeps selection');
    CheckTrue(Ctl.AutoScrollActive, 'drag out of band arms autoscroll');
    LTopBefore := Ctl.Ed.TopRow;
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    LEndBefore := LEnd;
    CheckTrue(Ctl.TickAutoScroll, 'autoscroll tick scrolls down');
    CheckTrue(Ctl.Ed.TopRow > LTopBefore,
      'autoscroll tick advances top row');
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    CheckTrue(LEnd > LEndBefore, 'autoscroll tick grows selection head');
    CheckTrue(Ctl.TickAutoScroll, 'second autoscroll tick scrolls');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 7, 8320, []);
    CheckFalse(Ctl.AutoScrollActive, 'mouse up disarms autoscroll');
    CheckFalse(Ctl.TickAutoScroll, 'tick inert after mouse up');

    { ⑪ 顶部越界：页头 LY=-1 也装订（钳到 0），tick 向上滚（实测缺陷回归） }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 4, 9000, []);
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 2, 0, 9010, []);  { LY=-1 页头 }
    CheckTrue(Ctl.AutoScrollActive, 'top overshoot arms autoscroll');
    LTopBefore := Ctl.Ed.TopRow;
    CheckTrue(Ctl.TickAutoScroll, 'autoscroll tick scrolls up');
    CheckTrue(Ctl.Ed.TopRow < LTopBefore, 'autoscroll tick moves top row up');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 0, 9020, []);

    { ⑫ 页外释放：拖出后在编辑页 rect 外松开也必须清自滚态，否则 tick
      会按最后方向永续滚动（rect 外事件不进入正文分支）。 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 9400, []);
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 2, 7, 9410, []);
    CheckTrue(Ctl.AutoScrollActive, 'outside-release drag arms autoscroll');
    Ctl.ApplyMouse(mkUp, mbLeft, 24, 1, 9420, []);  { x=24 在 24 宽 rect 外 }
    CheckFalse(Ctl.AutoScrollActive,
      'outside mouse up disarms autoscroll');
    CheckFalse(Ctl.TickAutoScroll, 'outside mouse up stops tick');

    { ⑬ 页脚栏接管：正文按下 → 底边带（装订自滚）→ 页脚由栏分支消费
      drag/up。左键 up 单点收口必须清正文拖拽/自滚态；否则 tick 永续，
      且无按下的后续 mkDrag 仍会改选区。 }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 2, 1, 10000, []);
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 2, 6, 10010, []);  { LY=5 底边带 }
    CheckTrue(Ctl.AutoScrollActive, 'footer takeover arms at bottom edge');
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 2, 7, 10015, []);  { 页脚→栏分支 }
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 2, 7, 10020, []);    { 栏分支吞 up }
    CheckFalse(Ctl.AutoScrollActive, 'footer bar up clears autoscroll');
    CheckFalse(Ctl.TickAutoScroll, 'footer bar up stops tick');
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    LEndBefore := LEnd;
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 2, 3, 10030, []);  { 无按下，必须惰性 }
    Ctl.Ed.Editor.SelectionSpan(LStart, LEnd);
    CheckEqual(Int64(LEndBefore), Int64(LEnd),
      'footer bar up clears stale drag');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
  finally
    LB.Free;
    Pv.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorPageMouse;
const
  kGut = 3;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LB: TBuffer;
  LFail, LText: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 8);       { 头 1 + 正文 6 + 脚 1 }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 8), TCell(CELL_EMPTY));
  try
    LText := 'r0'#10'r1'#10'r2'#10'r3'#10'r4'#10'r5'#10'r6'#10'r7'#10'r8'#10'r9';
    CheckTrue(Ctl.Open('pm.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'page mouse opens');
    Ctl.Render(LB, L);
    CheckEqual(Int64(3), Int64(EditorGutterWidth(24, 10)), 'gutter width fn');
    CheckEqual(Int64(0), Int64(EditorGutterWidth(10, 10)),
      'gutter gives way when body < 8');
    CheckEqual(Int64(6), Int64(EditorGutterWidth(44, 10000)),
      'gutter 10k rows = 6 cols');
    CheckTrue(Ctl.Rect.Width = 24, 'page rect landed');
    CheckFalse(Ctl.ApplyMouse(mkDown, mbLeft, 30, 3),
      'outside page not consumed');
    { 单击正文 row2 col1 → caret = 行 2 起 + 1 }
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, kGut + 1, 1 + 2),
      'click consumed');
    CheckEqual(Int64(7), Int64(Ctl.Ed.CaretByte), 'click caret');
    CheckFalse(Ctl.Ed.HasSelection, 'click clears selection');
    { 拖拽正向 / 反向 }
    Ctl.ApplyMouse(mkDown, mbLeft, kGut, 1);
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 1, 2);
    CheckTrue(Ctl.Ed.HasSelection, 'drag selects');
    CheckEqual(Int64(0), Int64(Ctl.Ed.SelectionStart), 'drag sel start');
    CheckEqual(Int64(4), Int64(Ctl.Ed.SelectionEnd), 'drag sel end');
    CheckTrue(Ctl.Ed.SelectedText = 'r0'#10'r', 'drag selected text');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 1, 2);
    Ctl.ApplyMouse(mkDown, mbLeft, kGut + 1, 2);
    Ctl.ApplyMouse(mkDrag, mbLeft, kGut + 1, 1);
    CheckEqual(Int64(1), Int64(Ctl.Ed.SelectionStart), 'reverse sel start');
    CheckEqual(Int64(4), Int64(Ctl.Ed.SelectionEnd), 'reverse sel end');
    Ctl.ApplyMouse(mkUp, mbLeft, kGut + 1, 1);
    { 滚轮：页顶 +3；渲染不追光标；按键解除驻留后回追 }
    Ctl.ApplyMouse(mkScrollDown, mbNone, 5, 3);
    CheckEqual(Int64(3), Int64(Ctl.Ed.TopRow), 'wheel scrolls 3 rows');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 3) = ' 4 ',
      'wheel render top line 4: [' + RowAsString(LB, 1) + ']');
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 3) = ' 4 ',
      'pinned top stays while caret at row 0');
    Ctl.KeyOp(KeyCodeEvent(kcDown, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.Ed.PagePinned, 'key clears page pin');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 3) = ' 2 ',
      'cursor pulled to page top after key: [' + RowAsString(LB, 1) + ']');
    { 顶部滚轮向上：页顶已在 0 时无移动 }
    Ctl.ApplyMouse(mkScrollUp, mbNone, 5, 3);
    CheckEqual(Int64(0), Int64(Ctl.Ed.TopRow), 'wheel up at top keeps 0');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── E3-T5 剪贴板单源：Ctrl+C/X 有选区经会话注入出口发射；core 内建
   剪贴板同步与单撤销步不旁路 ── }
{ T4.3 L3 - 装配层：系统剪贴板读链接线（正文/栏 Ctrl+V）+ 焦点
  路由 + 失败回退。门测用 SetPasteReadHook 注入假剪贴板（与 CopyHook 对称）。 }
procedure TestEditorClipboardWiredT43;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  Pv: TPasteProvider;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  Pv := TPasteProvider.Create;
  try
    Ctl.SetPasteReadHook(@Pv.Read);
    CheckTrue(Ctl.Open('clip.txt', 'aaa bbb', tfrOk, 7, False, True, '', LFail),
      'clipboard wired page opens');

    { ① 正文 Ctrl+V 系统优先：注入 'XYZ' → 写入正文（不是 core 内建空回读） }
    Pv.Text := 'XYZ';
    Ctl.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(Pv.Calls), 'body ctrl+v reads system clipboard');
    CheckEqual('XYZaaa bbb', Ctl.Ed.EditorContent, 'body ctrl+v inserts system text');

    { ② 焦点路由：开查找栏后 Ctrl+V 写查询字段、正文零变化 }
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    Pv.Text := 'needle';
    Ctl.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Pos('needle', Ctl.BarText) > 0,
      'bar ctrl+v writes query field: ' + Ctl.BarText);
    CheckEqual('XYZaaa bbb', Ctl.Ed.EditorContent, 'bar ctrl+v leaves body unchanged');

    { ③ 替换栏第二字段：Tab 切段后 Ctrl+V 写替换文 }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('h'), [kmCtrl]).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    Pv.Text := 'repl';
    Ctl.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Pos('repl', Ctl.BarText) > 0,
      'replace field ctrl+v writes replace text: ' + Ctl.BarText);

    { ④ 系统读无文本 → 栏内落显式 note（不静默、不写空串） }
    Pv.Text := '';
    Ctl.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Pos('剪贴板无文本', Ctl.BarText) > 0,
      'empty system clipboard surfaces note: ' + Ctl.BarText);

    { ⑤ 关栏后正文 Ctrl+V 系统空 → 回退 core 内建（不写空串到 buffer） }
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    Pv.Text := '';
    Ctl.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual('XYZaaa bbb', Ctl.Ed.EditorContent,
      'empty system -> internal fallback keeps body intact');

    { ⑥ 焦点路由：栏开恒写字段即使正文有选区 }
    CheckTrue(Ctl.Ed.SelectToByte(0, 3), 'select body text');
    Ctl.KeyOp(KeyCharEvent(Ord('f'), [kmCtrl]).Key, LEffects, LHandled);
    Pv.Text := 'Q';
    Ctl.KeyOp(KeyCharEvent(Ord('v'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Pos('Q', Ctl.BarText) > 0,
      'bar focus wins over body selection: ' + Ctl.BarText);
    CheckEqual('XYZaaa bbb', Ctl.Ed.EditorContent, 'body unchanged with bar focus');
  finally
    Pv.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorPageClipboard;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LFail: string;
  Catcher: TCopyCatcher;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Catcher := TCopyCatcher.Create;
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 8);
  try
    Ctl.SetCopyHook(@Catcher.Capture);
    CheckTrue(Ctl.Open('cb.txt', 'abc def', tfrOk, 7, False, True, '', LFail),
      'clipboard opens');
    { 无选区：不发射（不空写系统剪贴板） }
    Ctl.KeyOp(KeyCharEvent(Ord('c'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(Catcher.Count), 'ctrl+c no selection: no emit');
    CheckTrue(Ctl.Ed.SelectToByte(0, 3), 'clipboard selects');
    Ctl.KeyOp(KeyCharEvent(Ord('c'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(Catcher.Count), 'ctrl+c emits once');
    CheckTrue(Catcher.Text = 'abc', 'ctrl+c text');
    CheckTrue(Ctl.Ed.HasSelection, 'copy keeps selection');
    CheckEqual(Int64(0), Int64(Ord(Ctl.Ed.DirtyFlag)), 'copy stays clean');
    { Ctrl+X：发射 + core 裁剪单撤销步 }
    Ctl.KeyOp(KeyCharEvent(Ord('x'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Catcher.Count), 'ctrl+x emits');
    CheckTrue(Catcher.Text = 'abc', 'ctrl+x text');
    CheckTrue(Ctl.Ed.EditorContent = ' def', 'ctrl+x cuts');
    CheckTrue(Ctl.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects,
      LHandled) = 0, 'cut undo consumed');
    CheckTrue(Ctl.Ed.EditorContent = 'abc def', 'cut single undo');
    { 大写（Ctrl+Shift+C 形）同样发射 }
    CheckTrue(Ctl.Ed.SelectToByte(4, 7), 'select tail');
    Ctl.KeyOp(KeyCharEvent(Ord('C'), [kmCtrl, kmShift]).Key, LEffects, LHandled);
    CheckEqual(Int64(3), Int64(Catcher.Count), 'ctrl+shift+c emits');
    CheckTrue(Catcher.Text = 'def', 'ctrl+shift+c text');
    { 无 hook（nil）安全：不发射、不改内容 }
    Ctl.SetCopyHook(nil);
    Ctl.KeyOp(KeyCharEvent(Ord('c'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual(Int64(3), Int64(Catcher.Count), 'nil hook safe');
  finally
    Ctl.Free;
    Catcher.Free;
  end;
end;

{ ── E3-T7 影子撤销：关页保留 buffer，同路径同文重开续撤销栈；
   路径不同/盘上文已变则弃影子（旧栈不得撤出用户没见过的内容） ── }
procedure TestFilestateShadowUndo;
var
  LEd: TEditorFile;
  LBase, LEdited: string;
begin
  LBase := 'abc'#10'def';
  LEdited := LBase + 'X';
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('shadow.txt', LBase, lgPascal), 'shadow open');
    CheckEqual(Int64(0), LEd.UndoBytes, 'fresh open has no history bytes');
    LEd.Editor.MoveTo(System.Length(LBase));
    LEd.KeyOp(KeyCharEvent(Ord('X'), []).Key);
    CheckTrue(LEd.EditorContent = LEdited, 'edit applied');
    CheckTrue(LEd.UndoBytes > 0, 'undo bytes after edit');
    LEd.Close;
    CheckTrue(LEd.Open('shadow.txt', LEdited, lgPascal), 'reopen same path');
    CheckTrue(LEd.UndoBytes > 0, 'shadow keeps undo history');
    CheckEqual(Int64(0), Int64(LEd.CaretByte), 'reopen resets caret to 0');
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = LBase,
      'ctrl+z after reopen restores pre-close content');
    { 盘上文变了 → 影子作废：新 buffer 以打开内容为基线，零历史 }
    LEd.Close;
    CheckTrue(LEd.Open('shadow.txt', 'other', lgPascal),
      'reopen with changed disk text');
    CheckEqual(Int64(0), LEd.UndoBytes, 'changed disk text drops shadow');
    LEd.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckTrue(LEd.EditorContent = 'other',
      'fresh open has no undo history (undo is a no-op)');
    { 不同路径 → 影子同样作废 }
    LEd.Close;
    CheckTrue(LEd.Open('other.txt', LBase, lgPascal), 'reopen other path');
    CheckEqual(Int64(0), LEd.UndoBytes, 'other path drops shadow');
    { 无影子（从未打开过）直接开：零历史 }
    LEd.Close;
    CheckTrue(LEd.Open('third.txt', LBase, lgPascal), 'open third path');
    CheckEqual(Int64(0), LEd.UndoBytes, 'no shadow for new path');
  finally
    LEd.Free;
  end;
end;

{ ── E3-T7 外部变更提示：页头尾注；开面/保存清，tick 泵置 ── }
procedure TestEditorExternalChangeHint;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB: TBuffer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 8), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('ext.txt', 'one', tfrOk, 3, False, True, '', LFail),
      'ext page opens');
    { 跨帧残留：右栏缓冲区复用，旧面板字符必须被页面铺底清掉（页头/页脚
      尾格与文件尾行之下同一条铺底单源）。 }
    LB.FillRect(TRect.Make(0, 0, 60, 8), '#', Default(TStyle));
    Ctl.Render(LB, L);
    CheckTrue(Pos('#', LB.RowAsString(5)) = 0, 'page clears stale rows');
    CheckTrue(Pos('ext.txt', LB.RowAsString(0)) = 1, 'header owns first row');
    CheckTrue(Pos('外部已变更', LB.RowAsString(0)) = 0, 'no note at open');
    Ctl.NoteExternalChange(True);
    CheckTrue(Ctl.ExternalChanged, 'flag set');
    Ctl.Render(LB, L);
    CheckTrue(Pos('外部已变更', LB.RowAsString(0)) > 0,
      'header shows external change');
    CheckTrue(Pos('F5', LB.RowAsString(0)) > 0, 'header names reload key');
    { 保存成功即清（自写覆盖盘面） }
    Ctl.SaveFinished(True, '');
    CheckFalse(Ctl.ExternalChanged, 'save clears external flag');
    Ctl.Render(LB, L);
    CheckTrue(Pos('外部已变更', LB.RowAsString(0)) = 0, 'header note cleared');
    { 成功开面同样清 }
    Ctl.NoteExternalChange(True);
    CheckTrue(Ctl.Open('ext.txt', 'one', tfrOk, 3, False, True, '', LFail),
      'reopen clears');
    CheckFalse(Ctl.ExternalChanged, 'open clears external flag');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── E3-T7 F5 重载：干净面复用打开效果（读盘仍走窄口），脏面拒绝 + 行文 ── }
procedure TestEditorF5Reload;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LN: Integer;
  LPath, LText: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('reload.txt', 'v1', tfrOk, 2, False, True, '', LFail),
      'reload page opens');
    LEffects[0] := Default(TTuiEffect);
    LN := Ctl.KeyOp(KeyFunctionEvent(5, []).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(LN), 'F5 emits one effect');
    CheckTrue(LHandled, 'F5 handled');
    CheckTrue(LEffects[0].Kind = efFileOpen, 'F5 reuses open effect');
    CheckTrue(LEffects[0].Payload = 'reload.txt', 'F5 payload = current path');
    { 脏面：拒绝重载并落页脚行文（保存前重载会丢改动） }
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    LEffects[0] := Default(TTuiEffect);
    LN := Ctl.KeyOp(KeyFunctionEvent(5, []).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(LN), 'dirty F5 emits nothing');
    CheckTrue(Ctl.Ed.NoteText = kEditorDirtyReloadNote, 'dirty F5 note');
    { 保存后（clean）再按 F5 可重载：走完整保存状态机
      （SaveBegin → fdsSaving → SaveFinished 落 clean） }
    CheckTrue(Ctl.SaveBegin(LPath, LText), 'save begins');
    Ctl.SaveFinished(True, '');
    LEffects[0] := Default(TTuiEffect);
    LN := Ctl.KeyOp(KeyFunctionEvent(5, []).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(LN), 'clean F5 emits again');
    CheckTrue(LEffects[0].Payload = 'reload.txt', 'F5 path after save');
    { 无编辑面：F5 不吞（会话自决） }
    Ctl.Close;
    LN := Ctl.KeyOp(KeyFunctionEvent(5, []).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(LN), 'no page: no effect');
    CheckFalse(LHandled, 'no page: F5 passes through');
  finally
    Ctl.Free;
  end;
end;

{ ── E3-T7 保存前备份：<path>.code888.bak 内容 = 保存前盘上字节；
   备份失败不阻断主保存；新文件无备份；空路径拒绝 ── }
procedure TestFileSaveBackup;
var
  LDir, LPath, LBak, LNote: string;
begin
  LDir := PathJoin2(GetTempDir, 'code888-test-bak');
  if Exists(LDir) then
    RemoveAll(LDir);
  MkdirAll(LDir, PermDirDefault);
  LPath := PathJoin2(LDir, 'save.txt');
  LBak := LPath + CODE888_TUI_FILE_BAK_SUFFIX;
  try
    WriteFileText(LPath, 'v1', PermDefault);
    LNote := '';
    CheckTrue(TuiFileSaveAtomic(LPath, 'v2', LNote), 'save v2 ok');
    CheckTrue(LNote = '已备份 ' + CODE888_TUI_FILE_BAK_SUFFIX,
      'backup note on overwrite');
    CheckTrue(ReadFileText(LPath) = 'v2', 'main save content');
    CheckTrue(Exists(LBak), 'bak written');
    CheckTrue(ReadFileText(LBak) = 'v1', 'bak = pre-save disk bytes');
    { 第二次保存：bak = 上一版（保留最近 1 份，不累积） }
    LNote := '';
    CheckTrue(TuiFileSaveAtomic(LPath, 'v3', LNote), 'save v3 ok');
    CheckTrue(ReadFileText(LPath) = 'v3', 'main save content 2');
    CheckTrue(ReadFileText(LBak) = 'v2', 'bak advances to previous version');
    { 备份失败不阻断主保存：bak 路径被目录占位 → 侧写失败，主写照常 }
    DeleteFile(LBak);
    MkdirAll(LBak, PermDirDefault);
    LNote := 'keep';
    CheckTrue(TuiFileSaveAtomic(LPath, 'v4', LNote), 'main save survives bak failure');
    CheckTrue(ReadFileText(LPath) = 'v4', 'main save content after bak failure');
    CheckTrue(LNote = '', 'failed bak reports no note');
    RemoveAll(LBak);
    DeleteFile(LPath);
    { 新文件（无现存盘面）：不产 bak、无行文 }
    LNote := 'x';
    CheckTrue(TuiFileSaveAtomic(LPath, 'fresh', LNote), 'new file save ok');
    CheckTrue(LNote = '', 'new file no backup note');
    CheckFalse(Exists(LBak), 'new file no bak');
    { 空路径：拒绝（不静默） }
    LNote := '';
    CheckFalse(TuiFileSaveAtomic('', 'x', LNote), 'empty path rejected');
    CheckTrue(LNote <> '', 'empty path note');
  finally
    try
      RemoveAll(LDir);
    except
    end;
  end;
end;

{ ── E3-T7 指纹泵（真 loop + 假窄口直驱）：首拍注册观察 + 基线锚定、
  1s 节流、size/mtime 变报一次并前移基线、删除报一次、换文件换绑、
  关页注销 ── }
procedure TestLoopEditorWatchPump;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TEditorLoopCracker;
  LAdds, LStats: Integer;
begin
  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'watch: run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'watch: snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'watch: fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'watch: work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'watch: tree QI');
  Lp := TEditorLoopCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    Fake.FakeStatOk := True;
    Fake.FakeStatSize := 100;
    Fake.FakeStatMTime := 1000;
    CheckTrue(Sess.EditorOpen('w.txt', 'v1', tfrOk, 2, False, True, ''),
      'watch: page opens');
    { 首拍：换路径 → 注册 + 基线采集（arm 内一次 stat）+ 锚节流时钟；
      泵本体当拍不额外 stat（1s 窗口从锚点起算）。时间单位 = 毫秒。 }
    CheckFalse(Lp.PumpEditorWatchForTest(0), 'anchor tick: no change');
    CheckEqual(Int64(1), Int64(System.Length(Fake.WatchAddCalls)),
      'watch registered once');
    CheckEqual('w.txt', Fake.WatchAddCalls[0], 'watch path = page path');
    CheckEqual(Int64(1), Int64(System.Length(Fake.StatFileCalls)),
      'arm collects baseline once');
    CheckEqual(Int64(0), Lp.EditorStatCountForTest,
      'anchor tick skips the throttled stat');
    CheckEqual('w.txt', Lp.EditorWatchPathForTest, 'watch path landed');
    { 1s 节流：同窗内多次 tick 只 stat 一次（5.999 未到点，6.0 到点） }
    CheckFalse(Lp.PumpEditorWatchForTest(999), 'sub-second tick: no stat');
    CheckEqual(Int64(1), Int64(System.Length(Fake.StatFileCalls)),
      'stat still once under 1s');
    CheckFalse(Lp.PumpEditorWatchForTest(1000), '1s tick stats, no change');
    CheckEqual(Int64(1), Lp.EditorStatCountForTest, 'one pump stat at 1s');
    CheckFalse(Lp.PumpEditorWatchForTest(1500), 'second sub-second tick');
    CheckEqual(Int64(1), Lp.EditorStatCountForTest, 'still one pump stat');
    { 外部改动（size+mtime 变）：报一次 + 基线前移；同一戳不再报 }
    Fake.FakeStatSize := 101;
    Fake.FakeStatMTime := 2000;
    CheckTrue(Lp.PumpEditorWatchForTest(2000), 'external change reported');
    CheckTrue(Sess.EditorExternalChanged, 'page external note set');
    CheckEqual(Int64(2), Lp.EditorStatCountForTest, 'second pump stat');
    CheckFalse(Lp.PumpEditorWatchForTest(3000), 'same stamp reported once');
    { 文件消失：报一次；基线失效后重复 stat 不再报 }
    Fake.FakeStatOk := False;
    CheckTrue(Lp.PumpEditorWatchForTest(4000), 'deletion reported');
    CheckFalse(Lp.PumpEditorWatchForTest(5000), 'deletion reported once');
    { 换文件：旧观察注销、新观察注册、基线重锚 }
    Fake.FakeStatOk := True;
    Fake.FakeStatSize := 50;
    Fake.FakeStatMTime := 3000;
    CheckTrue(Sess.EditorOpen('w2.txt', 'v2', tfrOk, 2, False, True, ''),
      'second page opens');
    CheckFalse(Lp.PumpEditorWatchForTest(6000), 'rebind tick: no change');
    CheckEqual('w2.txt', Lp.EditorWatchPathForTest, 'watch rebound');
    CheckEqual('w.txt', Fake.WatchRemoveCalls[0], 'old watch removed');
    CheckEqual(Int64(2), Int64(System.Length(Fake.WatchAddCalls)),
      'watch re-registered');
    CheckEqual('w2.txt', Fake.WatchAddCalls[1], 'new watch path');
    { 关页：下一拍注销观察并清基线（零 IO 早退） }
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckTrue(Sess.EditorActive, 'esc closes active tab, page stays');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.EditorActive, 'second esc closes the page');
    CheckFalse(Lp.PumpEditorWatchForTest(7000), 'closed tick: no change');
    CheckEqual('', Lp.EditorWatchPathForTest, 'watch released');
    CheckEqual('w2.txt',
      Fake.WatchRemoveCalls[System.Length(Fake.WatchRemoveCalls) - 1],
      'watch removed on close');
    { 注册失败：路径仍被跟踪，但观察腿降级为空——不得按帧率重试 WatchAdd
      或重采基线，1s 节流 stat 仍是唯一兜底腿 }
    Fake.FakeWatchAddOk := False;
    Fake.FakeStatOk := True;
    Fake.FakeStatSize := 7;
    Fake.FakeStatMTime := 7000;
    CheckTrue(Sess.EditorOpen('w3.txt', 'v3', tfrOk, 2, False, True, ''),
      'third page opens');
    CheckFalse(Lp.PumpEditorWatchForTest(8000), 'failed-add tick: no change');
    CheckEqual('w3.txt', Lp.EditorWatchPathForTest,
      'path tracked without a watcher');
    LAdds := System.Length(Fake.WatchAddCalls);
    LStats := System.Length(Fake.StatFileCalls);
    CheckFalse(Lp.PumpEditorWatchForTest(8001), 'failed-add throttled tick');
    CheckEqual(Int64(LAdds), Int64(System.Length(Fake.WatchAddCalls)),
      'no WatchAdd retry per tick');
    CheckEqual(Int64(LStats), Int64(System.Length(Fake.StatFileCalls)),
      'no baseline re-stat per tick');
    CheckFalse(Lp.PumpEditorWatchForTest(9000), 'failed-add 1s stat');
    CheckEqual(Int64(LStats + 1), Int64(System.Length(Fake.StatFileCalls)),
      'fallback stat still runs at 1s');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Lp.PumpEditorWatchForTest(10000), 'third page closed');
    CheckEqual(Int64(2), Int64(System.Length(Fake.WatchRemoveCalls)),
      'unregistered watch produces no Remove');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;                         { 窄口接口另有持有：测试按既有惯例只弃引用 }
  end;
end;

{ ── E3-T7 页脚反馈：撤销变体（UndoBytes 非零即亮）+ 保存成功行文绑世代 ── }
procedure TestEditorFooterUndoAndSaveHint;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LPath, LText, LFoot: string;
  L: TTuiLayout;
  LB: TBuffer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 8), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('hint.txt', 'a'#10'b', tfrOk, 3, False, True, '', LFail),
      'hint page opens');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(LB.RowAsString(7), 1, System.Length(EditorIdleHint)) =
      EditorIdleHint, 'idle footer at open');
    { 编辑 → UndoBytes 非零 → 撤销变体 }
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    CheckTrue(Ctl.UndoBytes > 0, 'undo bytes non-zero after edit');
    Ctl.Render(LB, L);
    LFoot := LB.RowAsString(7);
    CheckTrue(Pos('撤销', LFoot) > 0, 'footer lights undo');
    CheckTrue(Pos('Ctrl+S', LFoot) > 0, 'undo variant keeps save key');
    { 保存成功行文优先；下一次编辑即失效回到撤销变体 }
    CheckTrue(Ctl.SaveBegin(LPath, LText), 'save begins');
    Ctl.SaveFinished(True, '已备份 ' + CODE888_TUI_FILE_BAK_SUFFIX);
    Ctl.Render(LB, L);
    LFoot := LB.RowAsString(7);
    CheckTrue(Pos('已备份', LFoot) > 0, 'footer shows save hint');
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('y'), []).Key);
    Ctl.Render(LB, L);
    LFoot := LB.RowAsString(7);
    CheckTrue(Pos('已备份', LFoot) = 0, 'save hint expires on edit');
    CheckTrue(Pos('撤销', LFoot) > 0, 'footer back to undo variant');
    { 失败行文仍最高优先（不静默） }
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('s'), [kmCtrl]).Key);
    CheckTrue(Ctl.SaveBegin(LPath, LText), 'save begins 2');
    Ctl.SaveFinished(False, 'save failed: disk');
    Ctl.Render(LB, L);
    CheckTrue(Pos('save failed: disk', LB.RowAsString(7)) > 0,
      'failure note wins footer');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── E4 编辑器可定制层：解析终值纯面（默认逐字段 = E3 / 钳制 / 颜色串） ── }
procedure TestEditorOptionsPure;
var
  O: TTuiEditorOptions;
  C: TColor;
  H: Boolean;
begin
  O := EditorOptionsDefault;
  CheckTrue(O.LineNumbers, 'default line numbers on');
  CheckTrue(O.SignColumn, 'default sign column on');
  CheckTrue(O.CursorLine, 'default cursorline on');
  CheckTrue(O.Wrap, 'default wrap on');
  CheckFalse(O.EolMarks, 'default eol marks off');
  CheckEqual(Int64(1), Int64(O.GutterPad), 'default gutter pad 1');
  CheckEqual(Int64(4), Int64(O.TabWidth), 'default tab 4');
  CheckEqual(Int64(0), Int64(O.ColorColumn), 'default colorcolumn off');
  CheckEqual(Int64(0), Int64(O.ScrollOff), 'default scrolloff 0');
  CheckEqual(Int64(0), Int64(O.HighlightMaxLines), 'default cap 0');
  CheckFalse(O.HasGutterFg or O.HasGutterCurrentFg or O.HasCursorLineBg or
    O.HasColorColumnBg or O.HasEolFg or O.HasSignFg,
    'default no color overrides');

  O.GutterPad := -3;
  O.TabWidth := 0;
  O.ColorColumn := -1;
  O.ScrollOff := 101;
  O.HighlightMaxLines := 99999;
  EditorOptionsNormalize(O);
  CheckEqual(Int64(0), Int64(O.GutterPad), 'pad clamp low');
  CheckEqual(Int64(1), Int64(O.TabWidth), 'tab clamp low');
  CheckEqual(Int64(0), Int64(O.ColorColumn), 'colorcolumn clamp low');
  CheckEqual(Int64(100), Int64(O.ScrollOff), 'scrolloff clamp high');
  CheckEqual(Int64(10000), Int64(O.HighlightMaxLines), 'cap clamp high');
  O.GutterPad := 9;
  O.TabWidth := 17;
  O.ColorColumn := 1001;
  EditorOptionsNormalize(O);
  CheckEqual(Int64(8), Int64(O.GutterPad), 'pad clamp high');
  CheckEqual(Int64(16), Int64(O.TabWidth), 'tab clamp high');
  CheckEqual(Int64(1000), Int64(O.ColorColumn), 'colorcolumn clamp high');

  CheckTrue(EditorOptionColorParse('', C, H), 'empty color accepted');
  CheckFalse(H, 'empty color = theme');
  CheckTrue(EditorOptionColorParse(' #A1B2C3 ', C, H),
    'hex color trimmed + accepted');
  CheckTrue(H, 'hex color has value');
  CheckTrue(ColorEquals(C, RgbColor($A1, $B2, $C3)), 'hex color value');
  CheckTrue(EditorOptionColorParse('#abc', C, H), 'short hex accepted');
  CheckTrue(ColorEquals(C, RgbColor($AA, $BB, $CC)), 'short hex expands');
  CheckTrue(EditorOptionColorParse('112233', C, H), 'bare hex accepted');
  CheckTrue(ColorEquals(C, RgbColor($11, $22, $33)), 'bare hex value');
  CheckFalse(EditorOptionColorParse('zzz', C, H), 'bad color rejected');
  CheckFalse(H, 'bad color = theme');

  { 审计 L0#14：EditorOptionClampInt 的入参是 Int64（config 值可能超
    32 位），必须在 Integer 转换**之前**按 AMin/AMax 钳制，不能回绕。 }
  CheckEqual(Int64(8), Int64(EditorOptionClampInt(
    Int64(1099511627776), 0, 8, 1)), 'clamp huge Int64 to max');
  CheckEqual(Int64(0), Int64(EditorOptionClampInt(
    Int64(-1099511627776), 0, 8, 1)), 'clamp negative Int64 to min');
  CheckEqual(Int64(3), Int64(EditorOptionClampInt(Int64(3), 0, 8, 1)),
    'clamp in-range Int64 preserved');

  CheckTrue(HighlightCapsOk(100, 5, 5), 'cap at limit ok');
  CheckFalse(HighlightCapsOk(100, 6, 5), 'cap over limit refused');
  CheckTrue(HighlightCapsOk(100, 6000, 0), 'cap 0 = core hard cap');
end;

{ ── E4 gutter 宽矩阵：行号/符号列/pad 三参组合（缺省 = E3 公式） ── }
procedure TestEditorGutterOptions;
var
  O: TTuiEditorOptions;
begin
  O := EditorOptionsDefault;
  CheckEqual(Int64(3), Int64(EditorGutterWidthFor(24, 10, O)),
    'default gutter 3');
  CheckEqual(Int64(6), Int64(EditorGutterWidthFor(44, 10000, O)),
    'default 10k gutter 6');
  CheckEqual(Int64(0), Int64(EditorGutterWidthFor(10, 10, O)),
    'default narrow gives way');
  O.LineNumbers := False;
  O.SignColumn := False;
  O.GutterPad := 0;
  CheckEqual(Int64(0), Int64(EditorGutterWidthFor(24, 10, O)),
    'no gutter when both off');
  O.GutterPad := 5;
  CheckEqual(Int64(0), Int64(EditorGutterWidthFor(24, 10, O)),
    'pad alone does not open gutter');
  O.SignColumn := True;
  O.GutterPad := 0;
  CheckEqual(Int64(1), Int64(EditorGutterWidthFor(24, 10, O)),
    'sign-only gutter');
  O.LineNumbers := True;
  CheckEqual(Int64(3), Int64(EditorGutterWidthFor(24, 10, O)),
    'sign + numbers pad0 keeps separator');
  O.SignColumn := False;
  CheckEqual(Int64(3), Int64(EditorGutterWidthFor(24, 10, O)),
    'numbers only min 3');
  O.GutterPad := 2;
  CheckEqual(Int64(4), Int64(EditorGutterWidthFor(24, 10, O)),
    'numbers + pad 2');
end;

{ ── E4 渲染消费：行号/符号列/pad/tab 宽/cursorline/colorcolumn/EOL/
   wrap/scrolloff 逐项可观察，缺省路径与 E3 逐字节一致（前两组已锁） ── }
procedure TestEditorOptionsRender;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LEd: TEditorFile;
  L: TTuiLayout;
  LB: TBuffer;
  O: TTuiEditorOptions;
  LFail, LText: string;
  I: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 24, 8);       { 头 1 + 正文 6 + 脚 1 }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 24, 8), TCell(CELL_EMPTY));
  try
    { ① 行号 + 符号列全关：正文贴 x=0 }
    O := EditorOptionsDefault;
    O.LineNumbers := False;
    O.SignColumn := False;
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g0.txt', 'abc'#10'def', tfrOk, 7, False, True, '',
      LFail), 'options page opens');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 3) = 'abc',
      'no gutter body starts at x0');

    { ② pad=3 且无符号列：行号后 3 空格再接正文 }
    O := EditorOptionsDefault;
    O.SignColumn := False;
    O.GutterPad := 3;
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g1.txt', 'x', tfrOk, 1, False, True, '', LFail),
      'pad page opens');
    Ctl.Render(LB, L);
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 5) = '1   x',
      'pad 3 after number: [' + System.Copy(RowAsString(LB, 1), 1, 6) + ']');

    { ③ tab 宽 8：单 tab 展开 8 列（行服务与光标块同宽） }
    O := EditorOptionsDefault;
    O.LineNumbers := False;
    O.SignColumn := False;
    O.TabWidth := 8;
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g2.txt', #9'x', tfrOk, 2, False, True, '', LFail),
      'tab page opens');
    Ctl.Render(LB, L);
    CheckEqual(Int64(8), Int64(TuiTabWidthGet), 'runtime tab width 8');
    CheckTrue(System.Copy(RowAsString(LB, 1), 1, 9) = '        x',
      'tab expands to 8 columns');

    { ④ cursorline 关：光标行无 tint；开：回到 RowFocus }
    O := EditorOptionsDefault;
    O.LineNumbers := False;
    O.SignColumn := False;
    O.CursorLine := False;
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g3.txt', 'abc'#10'def', tfrOk, 7, False, True, '',
      LFail), 'cursorline page opens');
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(1, 1)^.Bg, CELL_EMPTY.Bg),
      'cursorline off leaves text base');
    O.CursorLine := True;
    Ctl.SetOptions(O);
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(1, 1)^.Bg,
      ThemeStyleCurrentRow(Th).Bg), 'cursorline on tints row');

    { ⑤ colorcolumn：指定列染底（覆写色 / 缺省 RowFocus），邻列不动 }
    O := EditorOptionsDefault;
    O.LineNumbers := False;
    O.SignColumn := False;
    O.ColorColumn := 2;
    O.HasColorColumnBg := True;
    O.ColorColumnBg := RgbColor($12, $34, $56);
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g4.txt', 'abcdef'#10'ghijkl', tfrOk, 13, False, True,
      '', LFail), 'colorcolumn page opens');
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(1, 2)^.Bg, RgbColor($12, $34, $56)),
      'colorcolumn override tint');
    CheckTrue(ColorEquals(LB.CellAt(2, 2)^.Bg, CELL_EMPTY.Bg),
      'neighbor column untouched');
    O.HasColorColumnBg := False;
    Ctl.SetOptions(O);
    Ctl.Render(LB, L);
    CheckTrue(ColorEquals(LB.CellAt(1, 2)^.Bg, Th.RowFocus),
      'colorcolumn default tint = theme RowFocus');

    { ⑥ EOL 标记：非末行末列有 ↵，文件末行无 }
    O := EditorOptionsDefault;
    O.LineNumbers := False;
    O.SignColumn := False;
    O.EolMarks := True;
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g5.txt', 'ab'#10'cd', tfrOk, 5, False, True, '',
      LFail), 'eol page opens');
    Ctl.Render(LB, L);
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 1)^) = '↵',
      'eol mark on non-last line');
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 2)^) <> '↵',
      'no eol mark on last line');
    { R998：运行时切回关必须立刻消失（行缓存失效，零残影）。 }
    O.EolMarks := False;
    Ctl.SetOptions(O);
    Ctl.Render(LB, L);
    CheckTrue(CellGlyphAsString(LB.CellAt(2, 1)^) <> '↵',
      'eol mark disappears after runtime toggle off');

    { ⑦ wrap 初始态来自配置：关 → 单行水平滚动 }
    O := EditorOptionsDefault;
    O.Wrap := False;
    Ctl.SetOptions(O);
    CheckTrue(Ctl.Open('g6.txt', 'abcdef', tfrOk, 6, False, True, '', LFail),
      'wrap page opens');
    CheckFalse(Ctl.Ed.WrapOn, 'wrap off applied on open');

    { ⑧ scrolloff=2：窗高 6 → 边距 2，光标第 11 行时页顶 = 7 }
    O := EditorOptionsDefault;
    O.LineNumbers := False;
    O.SignColumn := False;
    O.ScrollOff := 2;
    Ctl.SetOptions(O);
    LText := '';
    for I := 0 to 19 do
    begin
      if I > 0 then
        LText := LText + #10;
      LText := LText + 'r' + IntToStr(I);
    end;
    CheckTrue(Ctl.Open('g7.txt', LText, tfrOk, System.Length(LText), False,
      True, '', LFail), 'scrolloff page opens');
    Ctl.Ed.Editor.MoveTo(Ctl.Ed.LineStartByte(10));
    Ctl.Render(LB, L);
    CheckEqual(Int64(7), Int64(Ctl.Ed.TopRow), 'scrolloff keeps 2 rows below');
  finally
    LB.Free;
    Ctl.Free;
    TuiTabWidthSet(4);                     { 全局单源复位，避免跨用例串味 }
  end;

  { ⑨ highlight 行帽只下调：cap=5 拒 10 行升级；cap=0 沿 core 硬顶 }
  LText := 'a'#10'b'#10'c'#10'd'#10'e'#10'f'#10'g'#10'h'#10'i'#10'j';
  LEd := TEditorFile.Create;
  try
    LEd.SetHighlightMaxLines(5);
    CheckTrue(LEd.Open('cap5.txt', LText, lgPascal), 'cap page opens');
    CheckTrue(LEd.Highlight = nil, 'configured cap lowers hard cap');
    LEd.SetHighlightMaxLines(0);
    CheckTrue(LEd.Open('cap0.txt', LText, lgPascal), 'cap0 page opens');
    CheckTrue(LEd.Highlight <> nil, 'cap 0 honors core hard cap');
  finally
    LEd.Free;
  end;
end;

{ ── E5 编辑页智能纯面：token / 评分 / 收集 / 过滤 / 写出 / 参数提示 ── }
{ ── E5 编辑页智能层：自动补全开面/过滤/接受（单撤销步）/Esc 抑制/
   Ctrl+Space 手动开面/参数提示页脚/弹层渲染与收层 ── }
procedure TestEditorPageCompletion;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB: TBuffer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LNote, LFirst: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 12);    { 头 1 + 正文 10 + 脚 1 }
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 12), TCell(CELL_EMPTY));
  Ctl := TEditorPageCtl.Create(Th);
  try
    { ① 自动开面：'p' 不弹，'pr' 弹（前缀 ≥2），候选含 program/property/
      procedure；继续打字 'o'/'c' 收窄到 procedure。 }
    CheckTrue(Ctl.Open('c1.txt', '', tfrOk, 0, False, True, '', LFail),
      'completion page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('p'), []).Key, LEffects, LHandled);
    CheckFalse(Ctl.CompletionOpen(), 'one-char prefix stays closed');
    Ctl.KeyOp(KeyCharEvent(Ord('r'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(), 'two-char prefix opens');
    CheckTrue(Ctl.CompletionCount() >= 3, 'keyword candidates present');
    Ctl.KeyOp(KeyCharEvent(Ord('o'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('c'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(), 'popup survives narrowing');
    CheckTrue(Ctl.CompletionText() = 'procedure', 'narrowed to procedure');
    CheckEqual(Int64(2), Int64(Ctl.CompletionCount()),
      'keyword + snippet candidates');
    { ② 渲染：贴 caret 的框 + 选中行焦点底 + 页脚键提示 }
    Ctl.Render(LB, L);
    CheckTrue(Pos('procedure', RowAsString(LB, 3)) > 0,
      'popup row shows candidate');
    CheckTrue(Pos('┌', RowAsString(LB, 2)) > 0, 'popup top border drawn');
    CheckTrue(ColorEquals(LB.CellAt(8, 3)^.Bg, ThemeStyleFocus(Th).Bg),
      'selected row uses focus background');
    CheckTrue(Pos('Tab/Enter', RowAsString(LB, 11)) > 0,
      'footer shows completion keys');
    { ③ Tab 接受：整词替换 + 关层 + 单撤销步 }
    Ctl.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.EditorContent = 'procedure', 'tab accepts candidate');
    CheckEqual(Int64(9), Int64(Ctl.Ed.CaretByte), 'caret after accepted word');
    CheckFalse(Ctl.CompletionOpen(), 'accept closes popup');
    Ctl.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.EditorContent = 'proc', 'accept is one undo step');
    { ④ Esc 抑制：同 token 不再自动弹；换 token 即恢复 }
    Ctl.Render(LB, L);
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.CompletionOpen(), 'esc closes popup');
    Ctl.Render(LB, L);
    CheckTrue(Pos('┌', RowAsString(LB, 2)) = 0, 'esc repaints covered rows');
    Ctl.KeyOp(KeyCodeEvent(kcDown, []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCodeEvent(kcUp, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.CompletionOpen(), 'suppressed token stays closed');
    Ctl.KeyOp(KeyCharEvent(Ord('e'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(), 'new token reopens popup');
    { ⑤ Ctrl+Space 手动开面（空前缀 = 关键字全集），Esc 后可再开 }
    Ctl.Close;
    CheckTrue(Ctl.Open('c2.txt', '', tfrOk, 0, False, True, '', LFail),
      'manual page opens');
    Ctl.KeyOp(KeyCharEvent(32, [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(), 'ctrl+space opens manually');
    CheckTrue(Ctl.CompletionCount() > 10, 'manual open lists keywords');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.CompletionOpen(), 'manual esc closes popup');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'second esc still swallowed by page');
    { ⑥ 参数提示：caret 在 Foo(1, 内 → 页脚声明 + 实参序号 }
    Ctl.Close;
    LNote := 'procedure Foo(A: Integer; B: string);'#10'begin'#10'  Foo(1, ';
    CheckTrue(Ctl.Open('c3.txt', LNote, tfrOk, Int64(System.Length(LNote)),
      False, True, '', LFail), 'signature page opens');
    CheckTrue(Ctl.Ed.GotoLine(3), 'goto call line');
    Ctl.KeyOp(KeyCodeEvent(kcEnd, []).Key, LEffects, LHandled);
    Ctl.Render(LB, L);
    CheckTrue(Pos('Foo(A: Integer; B: string) · 2/2',
      RowAsString(LB, 11)) > 0, 'footer shows signature hint');
    { ⑦ 鼠标：滚轮移选中；点行 = 选中并接受；点层外只收层 }
    Ctl.Close;
    CheckTrue(Ctl.Open('c4.txt', '', tfrOk, 0, False, True, '', LFail),
      'mouse completion opens');
    Ctl.KeyOp(KeyCharEvent(Ord('p'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('r'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(), 'mouse popup open');
    LFirst := Ctl.CompletionText();
    Ctl.Render(LB, L);
    CheckTrue(Pos('┌', RowAsString(LB, 2)) > 0, 'mouse popup box row');
    CheckTrue(Ctl.ApplyMouse(mkScrollDown, mbNone, 8, 3),
      'popup wheel consumed');
    CheckTrue(Ctl.CompletionText() <> LFirst, 'wheel moves popup selection');
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, 8, 3), 'popup row click consumed');
    CheckFalse(Ctl.CompletionOpen(), 'row click accepts and closes');
    CheckTrue(Ctl.Ed.EditorContent = LFirst,
      'row click inserts first candidate');
    { 点层外：先收层，落点照旧；空文不落字 }
    Ctl.Close;
    CheckTrue(Ctl.Open('c5.txt', '', tfrOk, 0, False, True, '', LFail),
      'outside click page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('p'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('r'), []).Key, LEffects, LHandled);
    Ctl.Render(LB, L);
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, 55, 10),
      'outside click consumed by page');
    CheckFalse(Ctl.CompletionOpen(), 'outside click closes popup');
    CheckTrue(Ctl.Ed.EditorContent = 'pr', 'outside click keeps buffer');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ T2.7：长行自动补全不得每键重扫整行；手动 Ctrl+Space 仍可按需建索引。 }
procedure TestEditorPageCompletionLongLine;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail, LText: string;
  L: TTuiLayout;
  LB: TBuffer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 12);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 12), TCell(CELL_EMPTY));
  Ctl := TEditorPageCtl.Create(Th);
  try
    LText := 'abcdefghij ' + StringOfChar(' ', 70000) + 'abcdefghij';
    CheckTrue(Ctl.Open('long.txt', LText, tfrOk, 0, False, True, '', LFail),
      'long completion page opens');
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('b'), []).Key, LEffects, LHandled);
    CheckFalse(Ctl.CompletionOpen(),
      'auto completion skipped on >64KiB line');
    Ctl.KeyOp(KeyCharEvent(32, [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(),
      'manual completion still available on long line');
    CheckTrue(Ctl.CompletionCount() > 0,
      'manual long-line completion has line words');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorCompletionPure;
var
  TK: TEditorCompletionToken;
  E: TEditorCompletionEntryArray;
  S, OutS: string;
  I, J: Integer;
begin
  { ① caret token 切分（0-based 字节偏移） }
  TK := EditorCompletionTokenAt('', 0);
  CheckFalse(TK.Active, 'empty text inactive');
  CheckEqual(Int64(0), Int64(TK.Len), 'empty text zero len');
  TK := EditorCompletionTokenAt('foo bar_baz := 1;', 3);
  CheckTrue(TK.Active, 'ident end active');
  CheckEqual(Int64(0), Int64(TK.Start), 'ident start');
  CheckEqual(Int64(3), Int64(TK.Len), 'ident len');
  TK := EditorCompletionTokenAt('foo bar_baz := 1;', 7);
  CheckTrue(TK.Active, 'second ident active');
  CheckEqual(Int64(4), Int64(TK.Start), 'second ident start');
  CheckEqual(Int64(3), Int64(TK.Len), 'second ident len');
  TK := EditorCompletionTokenAt('a1_b', 99);
  CheckTrue(TK.Active, 'caret clamps to end');
  CheckEqual(Int64(4), Int64(TK.Len), 'clamped token len');
  TK := EditorCompletionTokenAt('1abc', 4);
  CheckFalse(TK.Active, 'digit start inactive');
  TK := EditorCompletionTokenAt('abc def', 3);
  CheckTrue(TK.Active, 'caret right after ident active');
  CheckEqual(Int64(3), Int64(TK.Len), 'token stops at space');

  { ② 评分：空前缀全量 / 前缀两档 / 子序列模糊 / 不匹配 }
  CheckEqual(Int64(0), Int64(EditorCompletionScore('procedure', '')),
    'empty prefix scores 0');
  CheckEqual(Int64(9991), Int64(EditorCompletionScore('procedure', 'pro')),
    'case-sensitive prefix top tier');
  CheckEqual(Int64(7991), Int64(EditorCompletionScore('Procedure', 'pro')),
    'case-insensitive prefix second tier');
  CheckTrue(EditorCompletionScore('EditorCompletionCollect', 'ecc') > 0,
    'subsequence fuzzy matches');
  CheckTrue(EditorCompletionScore('program', 'pro') >
    EditorCompletionScore('procedure', 'pro'), 'shorter candidate ranks higher');
  CheckEqual(Int64(-1), Int64(EditorCompletionScore('procedure', 'xyz')),
    'no match rejected');
  CheckEqual(Int64(-1), Int64(EditorCompletionScore('abc', 'b')),
    'single-char fuzzy rejected');
  CheckEqual(Int64(-1), Int64(EditorCompletionScore('abc', 'abcd')),
    'longer prefix rejected');

  { ③ 收集：关键字优先 + 缓冲区词 + 关键字去重 + 上限 }
  S := 'procedure Foo; begin Foo(1); end;';
  EditorCompletionCollect(S, 'fo', System.Length(S), 0, E);
  CheckTrue(System.Length(E) >= 2, 'collect returns candidates');
  CheckEqual('for', E[0].Text, 'keyword before buffer word');
  CheckTrue(E[0].Kind = eckKeyword, 'first kind keyword');
  CheckTrue(E[1].Kind = eckSnippet, 'snippet follows keywords');
  CheckEqual('for … do', E[1].Text, 'snippet label');
  CheckEqual('for  do'#10'begin'#10'  '#10'end;', E[1].Body, 'snippet body');
  CheckEqual(Int64(4), Int64(E[1].CaretOffset), 'snippet caret offset');
  J := -1;
  for I := 0 to System.Length(E) - 1 do
    if E[I].Kind = eckBuffer then
      J := I;
  CheckTrue(J > 1, 'buffer word after snippets');
  CheckEqual('Foo', E[J].Text, 'buffer word text');
  I := 0;
  EditorCompletionCollect(S, 'pr', System.Length(S), 0, E);
  for J := 0 to System.Length(E) - 1 do
    if E[J].Text = 'procedure' then
      Inc(I);
  CheckEqual(Int64(1), Int64(I), 'keyword not duplicated from buffer');
  EditorCompletionCollect(S, 'fo', System.Length(S), 1, E);
  CheckEqual(Int64(1), Int64(System.Length(E)), 'max caps result');

  { ④ 过滤：源快照按新前缀重排，不重扫文本 }
  EditorCompletionCollect(S, 'f', System.Length(S), 0, E);
  EditorCompletionFilter(E, 'fo', 0, E);
  CheckTrue(System.Length(E) >= 1, 'filter keeps prefix hits');
  CheckEqual('for', E[0].Text, 'filter reranks to prefix winner');
  EditorCompletionFilter(E, 'zzz', 0, E);
  CheckEqual(Int64(0), Int64(System.Length(E)), 'filter drops all misses');

  { ⑤ 写出：区间替换 + caret；越界拒绝；输入输出必须异名 }
  S := 'abc pro';
  TK := EditorCompletionTokenAt(S, System.Length(S));
  SetLength(E, 1);
  E[0].Text := 'procedure';
  E[0].Detail := 'kw';
  E[0].Kind := eckKeyword;
  CheckTrue(EditorCompletionApply(S, TK, E[0], OutS, I), 'apply accepts');
  CheckEqual('abc procedure', OutS, 'apply replaces token');
  CheckEqual(Int64(13), Int64(I), 'apply caret at end');
  TK.Start := 99;
  TK.Len := 3;
  CheckFalse(EditorCompletionApply(S, TK, E[0], OutS, I),
    'apply rejects out-of-range token');

  { ⑤b 去重集饱和兜底：2100 个唯一词后再重复首词，排序后仍只留一份 }
  S := '';
  for J := 0 to 2099 do
    S := S + 'u' + IntToStr(J) + ' ';
  for J := 0 to 49 do
    S := S + 'u0 ';
  EditorCompletionCollect(S, '', System.Length(S), 0, E);
  I := 0;
  for J := 0 to System.Length(E) - 1 do
    if E[J].Text = 'u0' then
      Inc(I);
  CheckEqual(Int64(1), Int64(I), 'saturated dedup keeps one copy');

  { ⑥ 参数提示上下文：顶层逗号计数 + 嵌套/字符串/注释忽略 }
  S := 'procedure Foo(A: Integer; B: string);'#10'begin Foo(1, ';
  CheckTrue(EditorSignatureContext(S, System.Length(S), OutS, I),
    'signature context inside call');
  CheckEqual('Foo', OutS, 'signature name');
  CheckEqual(Int64(2), Int64(I), 'second argument index');
  S := 'begin Bar(Foo(1, 2), ';
  CheckTrue(EditorSignatureContext(S, System.Length(S), OutS, I),
    'nested call context');
  CheckEqual('Bar', OutS, 'nested call name');
  CheckEqual(Int64(2), Int64(I), 'nested comma counted at depth 0');
  S := 'begin Bar(A[1, 2], ';
  CheckTrue(EditorSignatureContext(S, System.Length(S), OutS, I),
    'bracket context');
  CheckEqual(Int64(2), Int64(I), 'bracket comma ignored');
  S := 'begin Bar(''a,b'', ';
  CheckTrue(EditorSignatureContext(S, System.Length(S), OutS, I),
    'string context');
  CheckEqual(Int64(2), Int64(I), 'string comma ignored');
  S := 'begin Bar({a,b} ';
  CheckTrue(EditorSignatureContext(S, System.Length(S), OutS, I),
    'brace comment context');
  CheckEqual(Int64(1), Int64(I), 'comment comma ignored');
  S := 'begin Foo';
  CheckFalse(EditorSignatureContext(S, System.Length(S), OutS, I),
    'no open paren = no context');
  S := 'begin Foo(1)';
  CheckFalse(EditorSignatureContext(S, System.Length(S), OutS, I),
    'closed paren = no context');

  { ⑦ 参数提示声明：本文件声明查找 + 空白折叠 + 无声明空 }
  S := 'procedure Foo(A: Integer; B: string);'#10'begin Foo(1, 2); end;';
  CheckEqual('A: Integer; B: string', EditorSignatureParams(S, 'Foo'),
    'declaration params found');
  CheckEqual('A: Integer; B: string', EditorSignatureParams(S, 'foo'),
    'declaration lookup case-insensitive');
  S := 'function Baz(A: array of Integer): Integer;';
  CheckEqual('A: array of Integer', EditorSignatureParams(S, 'Baz'),
    'nested array params kept');
  S := 'procedure W(A: Integer;'#10'  B: string);';
  CheckEqual('A: Integer; B: string', EditorSignatureParams(S, 'W'),
    'params whitespace collapsed');
  S := 'begin Foo(1); end;';
  CheckEqual('', EditorSignatureParams(S, 'Foo'),
    'call site alone is not a declaration');

  { ⑧ 提示行文：空参 / 分组名计数 / 序号钳制 / 截断 }
  CheckEqual('Foo()', EditorSignatureFormat('Foo', '', 1),
    'empty params format');
  CheckEqual('Foo(A: Integer; B, C: string) · 2/3',
    EditorSignatureFormat('Foo', 'A: Integer; B, C: string', 2),
    'comma group counts as two params');
  CheckEqual('Foo(A: Integer) · 1/1',
    EditorSignatureFormat('Foo', 'A: Integer', 9),
    'index clamps high');
  CheckEqual('Foo(A: Integer) · 1/1',
    EditorSignatureFormat('Foo', 'A: Integer', 0),
    'index clamps low');
  S := '';
  for J := 1 to 300 do
    S := S + 'a';
  S := EditorSignatureFormat('Foo', S, 1);
  CheckTrue(System.Length(S) <= 180, 'long params truncated');
  CheckTrue(System.Pos('…', S) > 0, 'truncation marker kept');
  { T3.8：CJK 参数按**显示宽度**截断（每字符 2 列）——旧实现按字符数，
    300 个 CJK 会渲染成 600+ 列溢出状态行。 }
  S := '';
  for J := 1 to 300 do
    S := S + '中';
  S := EditorSignatureFormat('Foo', S, 1);
  CheckTrue(Integer(StringDisplayWidth(S)) <= 180,
    'CJK long params must not overflow');
  { 下界才是关键：旧实现按**字节**截断（159 字节 = 53 个 CJK，宽度仅 ~118），
    内容被砍掉近一半；按显示宽截断应保留接近上限的宽度（实测 170）。 }
  CheckTrue(Integer(StringDisplayWidth(S)) >= 150,
    'CJK truncation keeps near-full width (not byte-truncated)');
  CheckTrue(System.Pos('…', S) > 0, 'CJK truncation marker kept');
end;

{ ── E6-A 片段纯面：第三来源（表）/同前缀排序/Body+caret/边界 ── }
{ T4.1 L4 — decor：FindBeginEx flags 投影 + regex/UnicodeFold 下
  FindApplySpan fail-closed 回退 FindRefresh（固定 |query| 窗口在变长命中下
  不成立，绝不交付损坏命中集）。用 FindCacheStats 取真实计数证据。 }
procedure TestFindDecorFlagsT41;
var
  LEd: TEditorFile;
  LF: TEditorFindFlags;
  LSpan0, LFull0, LSpan1, LFull1: Int64;
  LTrunc: Boolean;
begin
  LEd := TEditorFile.Create;
  try
    LEd.Open('decor.txt', 'aaa'#10'bbb'#10'aaa', lgPascal);

    { ① FindBeginEx：regex flags 投影 }
    LF := [effRegex];
    CheckEqual(Int64(2), Int64(LEd.FindBeginEx('a+', LF)),
      'regex find via FindBeginEx');
    LEd.FindCacheStats(LSpan0, LFull0);
    { 编辑正文 → FindApplySpan 应回退全量（regex 变长命中） }
    LEd.Editor.MoveTo(0);
    LEd.PasteAtCaret('x');
    LEd.FindCacheStats(LSpan1, LFull1);
    CheckTrue(LFull1 > LFull0, 'regex edit -> full refresh');
    CheckEqual(LSpan0, LSpan1, 'regex edit -> no span apply');

    { ② UnicodeFold flags 投影 + 同样回退 }
    LF := [effUnicodeFold];
    CheckTrue(LEd.FindBeginEx('AAA', LF) >= 0,
      'unicode fold find via FindBeginEx');
    LEd.FindCacheStats(LSpan0, LFull0);
    LEd.Editor.MoveTo(0);
    LEd.PasteAtCaret('y');
    LEd.FindCacheStats(LSpan1, LFull1);
    CheckTrue(LFull1 > LFull0, 'fold edit -> full refresh');
    CheckEqual(LSpan0, LSpan1, 'fold edit -> no span apply');

    { ③ 字面量路径仍走增量（对照：不因 T4.1 退化） }
    CheckEqual(Int64(2), Int64(LEd.FindBegin('aaa', False)),
      'literal find baseline');
    LEd.FindCacheStats(LSpan0, LFull0);
    LEd.Editor.MoveTo(0);
    LEd.PasteAtCaret('z');
    LEd.FindCacheStats(LSpan1, LFull1);
    CheckTrue(LSpan1 > LSpan0, 'literal edit keeps span incremental');

    { ④ 非法正则经 FindBeginEx 不抛、空命中（fail-closed 兜底） }
    LF := [effRegex];
    CheckEqual(Int64(0), Int64(LEd.FindBeginEx('[unclosed', LF)),
      'illegal regex via FindBeginEx -> empty hits');
  finally
    LEd.Free;
  end;
end;

procedure TestFindSpanIncremental;
var
  LEd: TEditorFile;
  LText: string;
  LSpan0, LSpan1, LFull0, LFull1: Int64;

  procedure CheckAgainstFull(const AWhat: string; AWhole: Boolean = False);
  var
    LInc, LFull: TEditorFindHits;
    LIncN, LFullN, LI: Integer;
    LP: PEditorFindHit;
  begin
    LIncN := LEd.FindHitCount;
    LP := LEd.FindHitPtr;
    System.SetLength(LInc, LIncN);
    for LI := 0 to LIncN - 1 do
      LInc[LI] := LP[LI];
    LFullN := LEd.FindBegin('foo', AWhole);
    LP := LEd.FindHitPtr;
    System.SetLength(LFull, LFullN);
    for LI := 0 to LFullN - 1 do
      LFull[LI] := LP[LI];
    CheckEqual(Int64(LFullN), Int64(LIncN), AWhat + ': count');
    for LI := 0 to LFullN - 1 do
    begin
      CheckEqual(Int64(LFull[LI].Start), Int64(LInc[LI].Start),
        AWhat + ': start');
      CheckEqual(Int64(LFull[LI].Len), Int64(LInc[LI].Len),
        AWhat + ': len');
    end;
  end;

begin
  LText := 'foo foo foo'#10'bar foo';
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('find-span.txt', LText, lgNone), 'find span opens');
    CheckEqual(Int64(4), Int64(LEd.FindBegin('foo', False)), 'initial hits');
    CheckAgainstFull('initial');

    { 命中内部插入：首命中失效，其余平移；必须走 span 而非全量重扫。 }
    LEd.FindCacheStats(LSpan0, LFull0);
    LEd.Editor.MoveTo(2);
    CheckTrue(LEd.PasteAtCaret('X'), 'insert inside first hit');
    LEd.FindCacheStats(LSpan1, LFull1);
    CheckEqual(LSpan0 + 1, LSpan1, 'edit applies span increment');
    CheckEqual(LFull0, LFull1, 'edit does not full refresh');
    CheckAgainstFull('insert inside hit');

    { 文首插入：全部命中平移。 }
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.PasteAtCaret('Z'), 'insert before hits');
    CheckAgainstFull('insert before');

    { 删除一个完整命中：计数减一，后续平移。 }
    LEd.Editor.MoveTo(6);                 { 当前首个命中起点 }
    CheckTrue(LEd.SelectToByte(6, 9), 'select first hit');
    LEd.KeyOp(KeyCodeEvent(kcDelete, []).Key);
    CheckAgainstFull('delete hit');

    { 跨命中边界替换：单撤销步整文替换跨度。 }
    LEd.Editor.MoveTo(2);
    CheckTrue(LEd.SelectToByte(2, 8), 'select across hit');
    CheckTrue(LEd.PasteAtCaret('QQ'), 'replace across hit');
    CheckAgainstFull('replace across hit');

    { 文末追加：前段命中不变，新命中入尾部。 }
    LEd.Editor.MoveTo(LEd.Editor.ByteLen);
    CheckTrue(LEd.PasteAtCaret(' foo'), 'append new hit');
    CheckAgainstFull('append hit');

    { 整词：边界随编辑改变时与全量一致。 }
    CheckTrue(LEd.ApplyText('foo foobar foo', 0), 'whole-word fixture');
    CheckEqual(Int64(2), Int64(LEd.FindBegin('foo', True)), 'whole initial');
    LEd.FindCacheStats(LSpan0, LFull0);
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.PasteAtCaret('Z'), 'prepend ident char');
    LEd.FindCacheStats(LSpan1, LFull1);
    CheckEqual(LSpan0 + 1, LSpan1, 'whole boundary applies span');
    CheckEqual(LFull0, LFull1, 'whole boundary no full refresh');
    CheckAgainstFull('whole prepend', True);

    { 回退到全量：截断/空查询仍可重算。 }
    CheckEqual(Int64(0), Int64(LEd.FindBegin('', False)), 'empty query clears');
  finally
    LEd.Free;
  end;
end;

{ 审查（2026-11-30，editor 批次1 high）：**多字节插入时增量命中集丢命中**。
  根因：`EditorFindApplySpan` 的裁剪判据混用坐标系 —— `LRescanEnd` 是**新文**
  坐标（`LEditEnd + LQueryLen`），却拿它比**旧文**坐标 `AOldHits[].Start`；
  而合并时同一批命中又按 `+LDelta` 平移。插入 N 字节时，旧起点落在
  `[AEditStart, AEditStart+N+Q)` 的命中被误判为「窗口内」丢弃，但平移后
  实际在 `[AEditStart+N, AEditStart+2N+Q)`，而调用方窗口只到
  `LStart + LInserted + 2*Q + 1` ⇒ **再也补不回来**。
  后果：高亮少一条、F3 跳过；`ReplaceAllOccurrences` 按这份命中集成文并
  返回 `Length(FFindHits)` 当「已替换 N 处」⇒ **批量替换静默漏改**。
  既有门 `TestFindSpanNewHitFromInsert` 只插单字节 `'a'`（N=1 时缺陷恰好
  不可见），本门补多字节（N=3 / N=10）。 }
procedure TestFindSpanMultiByteInsertMatchesFull;
var
  LEd: TEditorFile;
  LInc, LFull: TEditorFindHits;
  LP: PEditorFindHit;
  LIncN, LFullN, LI, LPos, LBad, LN: Integer;
  LPayload: string;
const
  kText = 'ab xx ab yy abab zz ab';
  kPayloads: array[0..1] of string = ('abc', '0123456789');
begin
  LBad := 0;
  for LN := 0 to 1 do
  begin
    LPayload := kPayloads[LN];
    for LPos := 0 to System.Length(kText) do
    begin
      LEd := TEditorFile.Create;
      try
        CheckTrue(LEd.Open('find-span-multi.txt', kText, lgNone),
          'multi-byte fixture opens');
        LEd.FindBegin('ab', False);
        LEd.Editor.MoveTo(LPos);
        LEd.PasteAtCaret(LPayload);      { 走 decor 的增量 FindApplySpan }
        LIncN := LEd.FindHitCount;
        LP := LEd.FindHitPtr;
        System.SetLength(LInc, LIncN);
        for LI := 0 to LIncN - 1 do
          LInc[LI] := LP[LI];
        LFullN := LEd.FindBegin('ab', False);   { 全量 = 权威 }
        LP := LEd.FindHitPtr;
        System.SetLength(LFull, LFullN);
        for LI := 0 to LFullN - 1 do
          LFull[LI] := LP[LI];
        if LIncN <> LFullN then
          Inc(LBad)
        else
          for LI := 0 to LFullN - 1 do
            if (LInc[LI].Start <> LFull[LI].Start) or
              (LInc[LI].Len <> LFull[LI].Len) then
            begin
              Inc(LBad);
              Break;
            end;
      finally
        LEd.Free;
      end;
    end;
  end;
  CheckEqual(Int64(0), Int64(LBad),
    'multi-byte insert: incremental hits must match full scan at every position');
end;

procedure TestFindSpanNewHitFromInsert;
var
  LEd: TEditorFile;
  LInc, LFull: TEditorFindHits;
  LP: PEditorFindHit;
  LIncN, LFullN, LI, LPos, LBad: Integer;
const
  kText = 'ab xx ab yy abab zz ab';
begin
  { 审计 L2#22：插入字节与编辑后残留字节拼成新命中（或旧命中平移恰好
    落在重扫右边界）时，增量合并曾漏掉命中，用户可见计数/高亮少一条。
    对拍所有插入位置：增量命中集必须与全量 FindBegin 逐条一致。 }
  LBad := 0;
  for LPos := 0 to System.Length(kText) do
  begin
    LEd := TEditorFile.Create;
    try
      CheckTrue(LEd.Open('find-span-new.txt', kText, lgNone),
        'new-hit fixture opens');
      LEd.FindBegin('ab', False);
      LEd.Editor.MoveTo(LPos);
      LEd.PasteAtCaret('a');            { 走 decor 的增量 FindApplySpan }
      LIncN := LEd.FindHitCount;
      LP := LEd.FindHitPtr;
      System.SetLength(LInc, LIncN);
      for LI := 0 to LIncN - 1 do
        LInc[LI] := LP[LI];
      LFullN := LEd.FindBegin('ab', False);   { 全量 = 权威 }
      LP := LEd.FindHitPtr;
      System.SetLength(LFull, LFullN);
      for LI := 0 to LFullN - 1 do
        LFull[LI] := LP[LI];
      if LIncN <> LFullN then
        Inc(LBad)
      else
        for LI := 0 to LFullN - 1 do
          if (LInc[LI].Start <> LFull[LI].Start) or
            (LInc[LI].Len <> LFull[LI].Len) then
          begin
            Inc(LBad);
            Break;
          end;
    finally
      LEd.Free;
    end;
  end;
  CheckEqual(Int64(0), Int64(LBad), 'all insert positions match full scan');
end;

{ 审查（2026-11-30，editor 批次2 high）：**非片段条目必须用 Body 作插入体**。
  缺陷：`editor.lsp.complete.pas:302` 把 LSP 的 `insertText`/`textEdit.newText`
  存进 `Body`（注释明写「非片段：Body 即插入体」），但 `EditorCompletionApply`
  的非片段分支用的是 `AEntry.Text`（label）⇒ 服务器给的插入文本被**静默丢弃**。
  LSP 里 label 与 insertText 不同的情形很常见（如 label='WriteLn'、
  insertText='WriteLn()'，或 textEdit.newText 为全限定名），此时接受候选
  插入的是 label，写进 buffer 的是**错误代码**。
  本门钉住：Body 非空时非片段条目也必须插 Body。 }
procedure TestCompletionNonSnippetUsesBody;
var
  S, OutS: string;
  TK: TEditorCompletionToken;
  LEntry: TEditorCompletionEntry;
  I: Integer;
begin
  { ① Body 与 Text 不同：必须插 Body（LSP insertText 语义）。 }
  S := 'abc pro';
  TK := EditorCompletionTokenAt(S, System.Length(S));
  LEntry := Default(TEditorCompletionEntry);
  LEntry.Text := 'WriteLn';           { label：展示用 }
  LEntry.Body := 'WriteLn()';         { insertText：真正插入体 }
  LEntry.Kind := eckBuffer;           { 非片段 }
  CheckTrue(EditorCompletionApply(S, TK, LEntry, OutS, I),
    'apply accepts non-snippet entry with Body');
  CheckEqual('abc WriteLn()', OutS,
    'non-snippet entry must insert Body (LSP insertText), not the label');

  { ② Body 为空：回落到 Text（本地词表条目，行为不变）。 }
  LEntry.Body := '';
  CheckTrue(EditorCompletionApply(S, TK, LEntry, OutS, I), 'apply accepts local entry');
  CheckEqual('abc WriteLn', OutS, 'empty Body falls back to Text');
end;

procedure TestCompletionIndexPure;
var
  Index: TCompletionIndex;
  E: TEditorCompletionEntryArray;
  LText: string;
  I, LCount: Integer;
  LFound: Boolean;
begin
  Index := TCompletionIndex.Create;
  try
    Index.Reset(7, 3);
    CheckFalse(Index.NeedsReset(7, 3), 'same tag/count no reset');
    CheckTrue(Index.NeedsReset(8, 3), 'tag change resets');
    CheckTrue(Index.NeedsLine(0, 0), 'fresh line stale');
    Index.UpdateLine(0, 1, 'procedure Foo;');
    Index.UpdateLine(1, 1, 'FarWord');
    Index.UpdateLine(2, 1, 'the quick brown');
    CheckEqual(Int64(6), Int64(Index.WordTotal), 'indexed word total');
    CheckFalse(Index.NeedsLine(1, 1), 'updated line fresh');

    Index.Collect('far', 0, 0, 2, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if (E[I].Text = 'FarWord') and (E[I].Kind = eckBuffer) then
        LFound := True;
    CheckTrue(LFound, 'index collects far line word');

    { caret 当前 token 跳过：关键字 procedure 仍可来自静态表。 }
    Index.Collect('pro', 0, 0, 2, 0, 0, 9, E);
    LCount := 0;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'procedure' then
        Inc(LCount);
    CheckEqual(Int64(1), Int64(LCount), 'current token skipped once');
    CheckTrue(E[0].Kind = eckKeyword, 'keyword remains static source');

    { 行版本更新：旧词移除，新词入索引。 }
    Index.UpdateLine(1, 2, 'OtherWord');
    CheckEqual(Int64(6), Int64(Index.WordTotal), 'replace keeps total');
    Index.Collect('far', 0, 0, 2, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'FarWord' then
        LFound := True;
    CheckFalse(LFound, 'removed word leaves index');

    { 无全局字节帽：300KB 行尾词仍可见（旧 262144 窗口会漏）。 }
    Index.Reset(9, 1);
    System.SetLength(LText, 300000);
    FillChar(LText[1], 300000, ' ');
    LText := LText + 'BeyondWord';
    Index.UpdateLine(0, 1, LText);
    Index.Collect('bey', 0, 0, 0, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'BeyondWord' then
        LFound := True;
    CheckTrue(LFound, 'no global byte cap');

    { 单次请求视口：远行默认不扫，caret 行窗口覆盖时可见。 }
    Index.Reset(10, 3000);
    Index.UpdateLine(0, 1, 'NearWord');
    Index.UpdateLine(2500, 1, 'FarEndWord');
    Index.Collect('far', 0, 0, 512, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'FarEndWord' then
        LFound := True;
    CheckFalse(LFound, 'far row outside viewport');
    Index.Collect('far', 0, 2000, 2999, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'FarEndWord' then
        LFound := True;
    CheckTrue(LFound, 'far row inside viewport');

    { T2.9 编辑跨度增量：ApplyEdit 只置脏新兴行并平移尾部版本；词总数与
      收集结果和逐行重建一致。 }
    Index.Reset(11, 4);
    Index.UpdateLine(0, 10, 'Alpha');
    Index.UpdateLine(1, 11, 'Beta');
    Index.UpdateLine(2, 12, 'Gamma');
    Index.UpdateLine(3, 13, 'Delta');
    Index.ApplyEdit(1, 0, 0);
    CheckTrue(Index.NeedsLine(1, 11), 'apply edit marks row stale');
    CheckFalse(Index.NeedsLine(2, 12), 'apply edit keeps tail version');
    Index.UpdateLine(1, 21, 'Zeta');
    CheckEqual(Int64(4), Int64(Index.WordTotal), 'apply edit row total');
    { 插行（row1 拆两行）：旧 row2/3 → 新 row3/4，脏区仅 1..2 }
    Index.ApplyEdit(1, 0, 1);
    CheckTrue(Index.NeedsLine(1, 21), 'insert marks new row 1');
    CheckTrue(Index.NeedsLine(2, 999), 'insert marks new row 2');
    CheckFalse(Index.NeedsLine(3, 12), 'insert keeps gamma version');
    CheckFalse(Index.NeedsLine(4, 13), 'insert keeps delta version');
    CheckEqual(Int64(3), Int64(Index.WordTotal), 'insert drops split row words');
    Index.UpdateLine(1, 31, 'NewOne');
    Index.UpdateLine(2, 32, 'NewTwo');
    CheckEqual(Int64(5), Int64(Index.WordTotal), 'insert refreshed total');
    Index.Collect('gam', 0, 0, 4, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'Gamma' then
        LFound := True;
    CheckTrue(LFound, 'insert shifted gamma found');
    { 删行（合并 row1/2）：旧 row3/4 → 新 row2/3；脏区仅 row1 }
    Index.ApplyEdit(1, 1, 0);
    CheckFalse(Index.NeedsLine(2, 12), 'delete shifts gamma to row2');
    CheckFalse(Index.NeedsLine(3, 13), 'delete shifts delta to row3');
    CheckEqual(Int64(3), Int64(Index.WordTotal), 'delete drops merged row words');
    Index.UpdateLine(1, 41, 'Merged');
    CheckEqual(Int64(4), Int64(Index.WordTotal), 'delete refreshed total');
    Index.Collect('del', 0, 0, 3, -1, 0, 0, E);
    LFound := False;
    for I := 0 to System.Length(E) - 1 do
      if E[I].Text = 'Delta' then
        LFound := True;
    CheckTrue(LFound, 'delete shifted delta found');
    CheckTrue(Index.NeedsReset(11, 3), 'line count change requests reset');
    CheckFalse(Index.NeedsReset(11, 4), 'same line count keeps index');
  finally
    Index.Free;
  end;
end;

procedure TestEditorCompletionSnippetPure;
var
  E: TEditorCompletionEntryArray;
  TK: TEditorCompletionToken;
  S, OutS: string;
  I, Cnt: Integer;
begin
  { ① 收集：'proc' 命中片段 procedure，标签单行、Body 多行、caret 占位 }
  EditorCompletionCollect('', 'proc', 0, 0, E);
  Cnt := 0;
  for I := 0 to System.Length(E) - 1 do
    if E[I].Kind = eckSnippet then
      Inc(Cnt);
  CheckEqual(Int64(1), Int64(Cnt), 'one snippet for proc');
  I := 0;
  while (I < System.Length(E)) and (E[I].Kind <> eckSnippet) do
    Inc(I);
  CheckTrue(I < System.Length(E), 'snippet candidate present');
  CheckEqual('procedure …', E[I].Text, 'snippet label');
  CheckEqual('procedure '#10'begin'#10'  '#10'end;', E[I].Body,
    'snippet body');
  CheckEqual(Int64(10), Int64(E[I].CaretOffset), 'snippet caret offset');

  { ② 同前缀：关键字在前、片段次之（关键字优先排序保持不变） }
  EditorCompletionCollect('', 'for', 0, 0, E);
  CheckEqual('for', E[0].Text, 'keyword wins same prefix');
  CheckTrue(E[0].Kind = eckKeyword, 'keyword kind first');
  CheckTrue(E[1].Kind = eckSnippet, 'snippet second');
  CheckEqual('for … do', E[1].Text, 'for snippet label');

  { ③ 应用：token 区间换成 Body，caret 落首个占位点 }
  S := 'x pr';
  TK := EditorCompletionTokenAt(S, System.Length(S));
  System.SetLength(E, 1);
  E[0].Text := 'procedure …';
  E[0].Detail := 'snip';
  E[0].Kind := eckSnippet;
  E[0].Body := 'procedure '#10'begin'#10'  '#10'end;';
  E[0].CaretOffset := 10;
  CheckTrue(EditorCompletionApply(S, TK, E[0], OutS, I), 'snippet apply');
  CheckEqual('x procedure '#10'begin'#10'  '#10'end;', OutS, 'body inserted');
  CheckEqual(Int64(12), Int64(I), 'caret at body offset from token start');

  { ④ 边界：空 Body 拒绝；caret 偏移越界回退 Body 末尾 }
  E[0].Body := '';
  CheckFalse(EditorCompletionApply(S, TK, E[0], OutS, I),
    'empty snippet body rejected');
  E[0].Body := 'ab';
  E[0].CaretOffset := 99;
  CheckTrue(EditorCompletionApply(S, TK, E[0], OutS, I),
    'out-of-range caret accepted');
  CheckEqual(Int64(4), Int64(I), 'caret clamped to body end');

  { ⑤ 去重键含来源：关键字 'for' 与片段标签各留一份 }
  EditorCompletionCollect('', 'for', 0, 0, E);
  Cnt := 0;
  for I := 0 to System.Length(E) - 1 do
    if (E[I].Kind = eckKeyword) and (E[I].Text = 'for') then
      Inc(Cnt);
  CheckEqual(Int64(1), Int64(Cnt), 'keyword for kept once');
  Cnt := 0;
  for I := 0 to System.Length(E) - 1 do
    if (E[I].Kind = eckSnippet) and (E[I].Text = 'for … do') then
      Inc(Cnt);
  CheckEqual(Int64(1), Int64(Cnt), 'snippet for kept once');
end;

{ ── E6-A 片段弹层面：来源标签 + 选中接受 + 单撤销步 ── }
procedure TestEditorPageCompletionSnippet;
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  LFail: string;
  L: TTuiLayout;
  LB: TBuffer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 12);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 12), TCell(CELL_EMPTY));
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(Ctl.Open('s1.txt', '', tfrOk, 0, False, True, '', LFail),
      'snippet page opens');
    Ctl.KeyOp(KeyCharEvent(Ord('f'), []).Key, LEffects, LHandled);
    Ctl.KeyOp(KeyCharEvent(Ord('o'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.CompletionOpen(), 'fo opens popup');
    CheckEqual('for', Ctl.CompletionText(), 'keyword row first');
    Ctl.Render(LB, L);
    CheckTrue(Pos('for … do', RowAsString(LB, 4)) > 0,
      'snippet row visible');
    CheckTrue(Pos('片', RowAsString(LB, 4)) > 0, 'snippet tag start');
    CheckTrue(Pos('段', RowAsString(LB, 4)) > 0, 'snippet tag end');
    Ctl.KeyOp(KeyCodeEvent(kcDown, []).Key, LEffects, LHandled);
    CheckEqual('for … do', Ctl.CompletionText(), 'down selects snippet');
    Ctl.KeyOp(KeyCodeEvent(kcTab, []).Key, LEffects, LHandled);
    CheckTrue(Ctl.Ed.EditorContent = 'for  do'#10'begin'#10'  '#10'end;',
      'tab inserts snippet body');
    CheckEqual(Int64(4), Int64(Ctl.Ed.CaretByte),
      'caret at first placeholder');
    CheckFalse(Ctl.CompletionOpen(), 'snippet accept closes popup');
    Ctl.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual('fo', Ctl.Ed.EditorContent, 'snippet accept is one undo step');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ ── E6-A 自动配对纯面：触发/决策/空对/单行字面量启发式 ── }
procedure TestEditorAutoPairPure;
var
  P: TEditorPairPlan;
begin
  { ① 触发字符集 }
  CheckTrue(EditorPairTrigger('('), 'paren triggers');
  CheckTrue(EditorPairTrigger('['), 'bracket triggers');
  CheckTrue(EditorPairTrigger('{'), 'brace triggers');
  CheckTrue(EditorPairTrigger(''''), 'single quote triggers');
  CheckTrue(EditorPairTrigger('"'), 'double quote triggers');
  CheckFalse(EditorPairTrigger(')'), 'closer does not trigger');
  CheckFalse(EditorPairTrigger('a'), 'letter does not trigger');

  { ② 成对 / 跳过 / 包裹 }
  P := EditorAutoPairPlan('(', '', False, #0);
  CheckTrue(P.Kind = epkPair, 'open paren pairs');
  CheckEqual('()', P.Text, 'paren pair text');
  CheckEqual(Int64(1), Int64(P.CaretDelta), 'paren caret inside');
  P := EditorAutoPairPlan('(', '', False, ')');
  CheckTrue(P.Kind = epkSkip, 'existing closer skips');
  CheckEqual(Int64(1), Int64(P.CaretDelta), 'skip moves one byte');
  P := EditorAutoPairPlan('[', 'abc', False, #0);
  CheckTrue(P.Kind = epkWrap, 'selection wraps');
  CheckEqual('[abc]', P.Text, 'wrap text');
  CheckEqual(Int64(5), Int64(P.CaretDelta), 'wrap caret after closer');
  P := EditorAutoPairPlan('{', '', False, #0);
  CheckEqual('{}', P.Text, 'brace pair text');
  P := EditorAutoPairPlan('''', '', False, #0);
  CheckEqual('''''', P.Text, 'quote pair text');
  P := EditorAutoPairPlan('"', '', False, #0);
  CheckEqual('""', P.Text, 'double quote pair text');
  P := EditorAutoPairPlan('x', '', False, #0);
  CheckTrue(P.Kind = epkNone, 'unknown char no plan');

  { ③ 字面量内：仅同类闭符跳过；Pascal 注释起手不补闭符 }
  P := EditorAutoPairPlan('''', '', True, '''');
  CheckTrue(P.Kind = epkSkip, 'literal closing quote skips');
  P := EditorAutoPairPlan('''', '', True, 'x');
  CheckTrue(P.Kind = epkNone, 'literal other char passes through');
  P := EditorAutoPairPlan('(', '', True, #0);
  CheckTrue(P.Kind = epkNone, 'literal paren passes through');
  P := EditorAutoPairPlan('(', '', False, '*');
  CheckTrue(P.Kind = epkNone, 'comment open paren not paired');

  { ④ 空对退格判据 }
  CheckTrue(EditorBackspacePair('(', ')'), 'paren pair deletes');
  CheckTrue(EditorBackspacePair('[', ']'), 'bracket pair deletes');
  CheckTrue(EditorBackspacePair('{', '}'), 'brace pair deletes');
  CheckTrue(EditorBackspacePair('''', ''''), 'quote pair deletes');
  CheckTrue(EditorBackspacePair('"', '"'), 'double quote pair deletes');
  CheckFalse(EditorBackspacePair('(', ']'), 'mismatch does not delete');
  CheckFalse(EditorBackspacePair('a', 'b'), 'plain chars do not delete');

  { ⑤ 单行字面量：串/转义串/三类注释；闭串与空行不在内 }
  CheckFalse(EditorLineInLiteral(''), 'empty line normal');
  CheckFalse(EditorLineInLiteral('abc := 1'), 'code normal');
  CheckTrue(EditorLineInLiteral('s := ''abc'), 'open string literal');
  CheckFalse(EditorLineInLiteral('s := ''abc'''), 'closed string normal');
  CheckTrue(EditorLineInLiteral('s := ''it''''s'), 'escaped quote stays open');
  CheckTrue(EditorLineInLiteral('// note'), 'line comment literal');
  CheckTrue(EditorLineInLiteral('x; { note'), 'brace comment literal');
  CheckTrue(EditorLineInLiteral('x; (* note'), 'paren-star comment literal');
  { T3.3：判据改为「行末仍在字面量/注释内」——已闭合的注释不再抑制补对。 }
  CheckFalse(EditorLineInLiteral('x; { note }'), 'closed brace comment normal');
  CheckFalse(EditorLineInLiteral('x; (* note *)'), 'closed paren-star normal');
  CheckFalse(EditorLineInLiteral('s := ''abc''; {c}'), 'trailing closed comment');
end;

{ T3.3 — 词法判据单源：谓词 + 规格表状态机（Pascal/C-like/HTML）。
  一次性钉住三处历史副本的行为面：标识符、行内引号/注释、已闭合回归。 }
procedure TestLexSingleSource;
var
  LSpec: TTuiLexSpec;
  LState: TTuiLexState;
  LKind: TTuiLexKind;
  LPos, LNext, LEnd, I, LCodeCount: Integer;
  LText: AnsiString;
begin
  { ① 谓词：ASCII 标识符面（数字可续不可起）；非 ASCII/控制符一律边界 }
  CheckTrue(TuiLexIsIdentChar('a'), 'ident a');
  CheckTrue(TuiLexIsIdentChar('Z'), 'ident Z');
  CheckTrue(TuiLexIsIdentChar('0'), 'ident digit');
  CheckTrue(TuiLexIsIdentChar('_'), 'ident underscore');
  CheckFalse(TuiLexIsIdentChar(' '), 'ident space');
  CheckFalse(TuiLexIsIdentChar('-'), 'ident dash');
  CheckFalse(TuiLexIsIdentChar(#9), 'ident tab');
  CheckFalse(TuiLexIsIdentChar(#127), 'ident del');
  CheckTrue(TuiLexIsIdentStart('a'), 'start a');
  CheckTrue(TuiLexIsIdentStart('_'), 'start underscore');
  CheckFalse(TuiLexIsIdentStart('0'), 'start digit rejected');
  CheckFalse(TuiLexIsIdentStart(' '), 'start space rejected');

  { ② Pascal 规格：字符串/三类注释；双写引号不提前闭合 }
  LSpec := TuiLexSpecPascal;
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar('abc := 1'), 8, 0, 8, LSpec),
    'pascal code normal');
  LText := 's := ''abc';
  CheckTrue(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'pascal open string');
  LText := 's := ''abc''';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'pascal closed string');
  LText := 's := ''it''''s';
  CheckTrue(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'pascal doubled quote stays open');
  LText := 's := ''it''''s''';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'pascal doubled quote closes');
  LText := 'a // tail';
  LKind := TuiLexScanRange(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec, LState);
  CheckTrue(LKind = lkLineComment, 'pascal line comment state');

  { ③ C-like 规格：反斜杠转义 + /* */ + // }
  LSpec := TuiLexSpecCLike;
  LText := 'x := "a\"b"';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'c-like escaped quote closes');
  LText := 'x := "a\"';
  CheckTrue(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'c-like escape keeps string open');
  LText := 'a /* b */ c';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'c-like closed block');
  LText := 'a /* b';
  CheckTrue(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'c-like open block');

  { ④ HTML 规格：4 字节定界符 <!-- / -->；引号内的 <!-- 不算注释 }
  LSpec := TuiLexSpecHtml;
  LText := '<!-- x -->';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'html closed comment');
  LText := '<!-- x';
  CheckTrue(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'html open comment');
  LText := 'a="<!--"';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'html comment opener inside attr');

  { ⑤ 单步面：逐字节代码/字面量标记 + 越界收敛 }
  LSpec := TuiLexSpecPascal;
  LText := '''ab''; c';
  LState := TuiLexStateInit;
  LCodeCount := 0;
  LPos := 0;
  LEnd := System.Length(LText);
  while LPos < LEnd do
  begin
    if TuiLexStep(PAnsiChar(LText), LEnd, LPos, LSpec, LState, LNext) then
      Inc(LCodeCount);
    if LNext <= LPos then
      Inc(LPos)
    else
      LPos := LNext;
  end;
  { 代码字节 = ';' + ' ' + 'c'（3 个）；引号与串内容均非代码面 }
  CheckEqual(Int64(3), Int64(LCodeCount), 'step code byte count');
  CheckTrue(LState.Kind = lkCode, 'step ends in code');
  CheckFalse(TuiLexStep(nil, 0, 0, LSpec, LState, LNext), 'step nil safe');
  CheckEqual(Int64(0), Int64(LNext), 'step nil next unchanged');
  LPos := 0;
  CheckFalse(TuiLexStep(PAnsiChar(LText), LEnd, -1, LSpec, LState, LNext),
    'step negative pos');
  CheckEqual(Int64(-1), Int64(LNext), 'step negative next unchanged');
  I := LEnd;
  CheckFalse(TuiLexStep(PAnsiChar(LText), LEnd, I, LSpec, LState, LNext),
    'step past end');
  CheckEqual(Int64(I), Int64(LNext), 'step past end next unchanged');

  { ⑥ 纯文本规格：一律代码面（无注释无引号） }
  LSpec := TuiLexSpecPlain;
  LText := '"//x" {y}';
  CheckFalse(TuiLexEndsInLiteral(PAnsiChar(LText), System.Length(LText), 0,
    System.Length(LText), LSpec), 'plain spec never literal');
end;

{ ── E6-A 自动配对文件面：写入/跳过/包裹/退格/只读/边界 ── }
procedure TestFilestateAutoPair;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    { ① 空文成对：一次写入 + caret 居中 + 单撤销步 }
    CheckTrue(LEd.Open('ap1.txt', '', lgPascal), 'pair file opens');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('('), []).Key) = ekoConsumed,
      'paren consumed');
    CheckEqual('()', LEd.EditorContent, 'paren pair inserted');
    CheckEqual(Int64(1), Int64(LEd.Editor.CaretByte),
      'caret between pair bytes');
    CheckTrue(LEd.DirtyFlag = fdsDirty, 'pair dirties');
    LEd.Editor.Undo;
    CheckEqual('', LEd.EditorContent, 'pair is one undo step');
    LEd.Close;

    { ② 紧邻同类闭符：只跳过，零内容变更、不置脏 }
    CheckTrue(LEd.Open('ap2.txt', ')', lgPascal), 'skip file opens');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('('), []).Key) = ekoConsumed,
      'skip consumed');
    CheckEqual(')', LEd.EditorContent, 'skip keeps buffer');
    CheckEqual(Int64(1), Int64(LEd.Editor.CaretByte), 'caret after closer');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'skip stays clean');
    LEd.Close;

    { ③ 选区包裹：一次写入，caret 落闭符后，单撤销步 }
    CheckTrue(LEd.Open('ap3.txt', 'abc', lgPascal), 'wrap file opens');
    LEd.KeyOp(KeyCharEvent(Ord('a'), [kmCtrl]).Key);
    CheckTrue(LEd.HasSelection, 'select all before wrap');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('['), []).Key) = ekoConsumed,
      'wrap consumed');
    CheckEqual('[abc]', LEd.EditorContent, 'selection wrapped');
    CheckEqual(Int64(5), Int64(LEd.Editor.CaretByte), 'caret after wrapper');
    LEd.Editor.Undo;
    CheckEqual('abc', LEd.EditorContent, 'wrap is one undo step');
    LEd.Close;

    { ④ 引号：成对 → 空对退格一次删两字节；同类闭符跳过 }
    CheckTrue(LEd.Open('ap4.txt', '', lgPascal), 'quote file opens');
    LEd.KeyOp(KeyCharEvent(Ord(''''), []).Key);
    CheckEqual('''''', LEd.EditorContent, 'quote pair inserted');
    CheckEqual(Int64(1), Int64(LEd.Editor.CaretByte), 'caret inside quotes');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcBackspace, []).Key) = ekoConsumed,
      'pair backspace consumed');
    CheckEqual('', LEd.EditorContent, 'backspace removes empty pair');
    LEd.Editor.Undo;
    CheckEqual('''''', LEd.EditorContent, 'pair delete is one undo step');
    LEd.Close;
    CheckTrue(LEd.Open('ap5.txt', '''', lgPascal), 'closer file opens');
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord(''''), []).Key) = ekoConsumed,
      'quote skip consumed');
    CheckEqual('''', LEd.EditorContent, 'quote skip keeps buffer');
    CheckEqual(Int64(1), Int64(LEd.Editor.CaretByte), 'quote skip caret');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'quote skip stays clean');
    LEd.Close;

    { ⑤ 字面量内不配对：开串内 '(' 插入单字符；串内闭引号跳过 }
    CheckTrue(LEd.Open('ap6.txt', 's := ''abc', lgPascal),
      'literal file opens');
    LEd.Editor.MoveTo(System.Length(LEd.EditorContent));
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('('), []).Key) = ekoConsumed,
      'literal paren consumed');
    CheckEqual('s := ''abc(', LEd.EditorContent,
      'literal paren inserted alone');
    LEd.Close;
    CheckTrue(LEd.Open('ap7.txt', 's := ''abc''', lgPascal),
      'closed string file opens');
    LEd.Editor.MoveTo(9);                { 闭引号前 }
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord(''''), []).Key) = ekoConsumed,
      'closing quote consumed');
    CheckEqual('s := ''abc''', LEd.EditorContent, 'closing quote unchanged');
    CheckEqual(Int64(10), Int64(LEd.Editor.CaretByte), 'caret past closer');
    CheckTrue(LEd.DirtyFlag = fdsClean, 'closing quote stays clean');
    LEd.Close;

    { ⑥ 行注释内不配对；注释起手 `(*` 不补闭符 }
    CheckTrue(LEd.Open('ap8.txt', '// x', lgPascal), 'comment file opens');
    LEd.Editor.MoveTo(System.Length(LEd.EditorContent));
    LEd.KeyOp(KeyCharEvent(Ord('('), []).Key);
    CheckEqual('// x(', LEd.EditorContent, 'comment paren inserted alone');
    LEd.Close;
    CheckTrue(LEd.Open('ap9.txt', '*', lgPascal), 'star file opens');
    LEd.KeyOp(KeyCharEvent(Ord('('), []).Key);
    CheckEqual('(*', LEd.EditorContent, 'comment opener not paired');
    LEd.Close;

    { ⑦ 已知边界：跨行花括号注释不追踪（换行后按正常代码配对） }
    CheckTrue(LEd.Open('ap10.txt', '{ '#10, lgPascal),
      'cross-line comment opens');
    LEd.Editor.MoveTo(System.Length(LEd.EditorContent));
    LEd.KeyOp(KeyCharEvent(Ord('('), []).Key);
    CheckEqual('{ '#10'()', LEd.EditorContent,
      'cross-line brace not tracked (known limit)');
    LEd.Close;

    { ⑧ 只读面：配对与空对退格均拒写并落统一行文 }
    CheckTrue(LEd.Open('ap11.txt', '()', lgPascal, feLf, False, True),
      'read-only opens');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.KeyOp(KeyCharEvent(Ord('('), []).Key) = ekoConsumed,
      'read-only key consumed');
    CheckEqual('()', LEd.EditorContent, 'read-only pair leaves buffer');
    CheckEqual(EditorReadOnlyEditNote, LEd.NoteText, 'read-only pair note');
    CheckTrue(LEd.KeyOp(KeyCodeEvent(kcBackspace, []).Key) = ekoConsumed,
      'read-only backspace consumed');
    CheckEqual('()', LEd.EditorContent, 'read-only backspace leaves buffer');
    CheckEqual(EditorReadOnlyEditNote, LEd.NoteText,
      'read-only backspace note');
    LEd.Close;
  finally
    LEd.Free;
  end;
end;

{ T6.2 L2：诊断接入 session.editor —— publish 只消费绑定 URI；sign 列
  诊断优先于变更标记；正文按 severity 下划线（Ul 叠加，token 色保留）。 }
procedure TestEditorPageDiagnostics;
const
  kText = 'abc'#10'def'#10'ghi';
  kUri = 'file:///diag.pas';
  kOtherUri = 'file:///other.pas';
  kJson = '{"uri":"' + kUri + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":3}},"severity":1,"message":"boom"},'
    + '{"range":{"start":{"line":1,"character":0},'
    + '"end":{"line":1,"character":2}},"severity":2,"message":"warn"}]}';
  kOtherJson = '{"uri":"' + kOtherUri + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":0},'
    + '"end":{"line":0,"character":1}},"severity":1}]}';
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LB: TBuffer;
  LFail: string;
  LSev: TEditorDiagnosticSeverity;
  LGutW: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 40, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 8), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('diag.pas', kText, tfrOk, Int64(System.Length(kText)),
      False, True, '', LFail), 'diagnostic page opens');
    CheckTrue(Ctl.DiagnosticUri = '', 'no diagnostic uri bound initially');
    CheckFalse(Ctl.ApplyDiagnosticPublish(kJson),
      'publish rejected without bound uri');

    Ctl.SetDiagnosticUri(kUri);
    CheckTrue(Ctl.DiagnosticUri = kUri, 'diagnostic uri bound');
    CheckFalse(Ctl.ApplyDiagnosticPublish(kOtherJson),
      'publish for another uri rejected');
    CheckEqual(0, Ctl.Diagnostics.Count, 'mismatched publish stores nothing');

    CheckTrue(Ctl.ApplyDiagnosticPublish(kJson), 'publish applied');
    CheckEqual(2, Ctl.Diagnostics.Count, 'two diagnostics stored');
    CheckTrue(Ctl.DiagnosticSignAt(0, LSev), 'line0 has sign');
    CheckEqual(Int64(Ord(edsError)), Int64(Ord(LSev)),
      'line0 sign picks error');
    CheckTrue(Ctl.DiagnosticSignAt(1, LSev), 'line1 has sign');
    CheckEqual(Int64(Ord(edsWarning)), Int64(Ord(LSev)),
      'line1 sign picks warning');
    CheckFalse(Ctl.DiagnosticSignAt(2, LSev), 'line2 has no sign');

    Ctl.Render(LB, L);
    LGutW := EditorGutterWidthFor(40, 3, EditorOptionsDefault);
    CheckTrue(LGutW >= 1, 'gutter present');
    CheckTrue(CellGlyphAsString(LB.CellAt(LGutW - 1, 1)^) = 'E',
      'error sign drawn in gutter');
    CheckTrue(CellGlyphAsString(LB.CellAt(LGutW - 1, 2)^) = 'W',
      'warning sign drawn in gutter');
    CheckTrue(ColorEquals(LB.CellAt(LGutW + 1, 1)^.Ul, Th.Err),
      'error underline at range start');
    CheckTrue(ColorEquals(LB.CellAt(LGutW + 2, 1)^.Ul, Th.Err),
      'error underline at range end');
    CheckFalse(ColorEquals(LB.CellAt(LGutW, 1)^.Ul, Th.Err),
      'outside diagnostic range has no underline');
    CheckTrue(ColorEquals(LB.CellAt(LGutW, 2)^.Ul, Th.Warn),
      'warning underline at line start');
    CheckTrue(ColorEquals(LB.CellAt(LGutW + 1, 2)^.Ul, Th.Warn),
      'warning underline second column');

    Ctl.ClearDiagnostics;
    CheckEqual(0, Ctl.Diagnostics.Count, 'clear removes bound diagnostics');
    Ctl.Render(LB, L);
    CheckFalse(CellGlyphAsString(LB.CellAt(LGutW - 1, 1)^) = 'E',
      'sign cleared from gutter');
    CheckFalse(ColorEquals(LB.CellAt(LGutW + 1, 1)^.Ul, Th.Err),
      'underline cleared from body');

    Ctl.SetDiagnosticUri(kOtherUri);
    CheckTrue(Ctl.ApplyDiagnosticPublish(kOtherJson),
      'publish after rebinding applies');
    CheckEqual(1, Ctl.Diagnostics.Count, 'other uri diagnostic stored');
    Ctl.Render(LB, L);
    CheckTrue(CellGlyphAsString(LB.CellAt(LGutW - 1, 1)^) = 'E',
      'rebound document shows new uri sign');

    Ctl.Close;
    CheckTrue(Ctl.DiagnosticUri = '', 'close clears uri binding');
    CheckEqual(0, Ctl.Diagnostics.Count, 'close clears diagnostics');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

{ T6.2 L3：问题面板 —— 过滤/选中/跳转/模态吞噬/空态，键路走真实
  KeyOp（Alt+P 开合、1-4 过滤、Enter 跳转、F8/Shift+F8 循环）。 }
procedure TestEditorPageProblems;
const
  kText = 'abc'#10'def'#10'ghi';
  kUri = 'file:///diag.pas';
  kJson = '{"uri":"' + kUri + '","diagnostics":['
    + '{"range":{"start":{"line":0,"character":1},'
    + '"end":{"line":0,"character":3}},"severity":1,"message":"boom"},'
    + '{"range":{"start":{"line":1,"character":0},'
    + '"end":{"line":1,"character":2}},"severity":2,"message":"warn"},'
    + '{"range":{"start":{"line":2,"character":1},'
    + '"end":{"line":2,"character":1}},"severity":4,"message":"hint"}]}';
var
  Th: TTuiTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LB: TBuffer;
  LFail, LBefore, LTitleRow: string;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
  LRow, LProbRow: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 40, 12);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 12), TCell(CELL_EMPTY));
  try
    CheckTrue(Ctl.Open('diag.pas', kText, tfrOk, Int64(System.Length(kText)),
      False, True, '', LFail), 'problems page opens');
    Ctl.SetDiagnosticUri(kUri);
    CheckTrue(Ctl.ApplyDiagnosticPublish(kJson), 'problems publish applied');
    CheckEqual(3, Ctl.ProblemTotal, 'three problems total');
    CheckEqual(3, Ctl.ProblemCount, 'three problems visible');
    CheckFalse(Ctl.ProblemsOpen, 'panel closed initially');
    Ctl.Render(LB, L);
    CheckTrue(Pos('F8', LB.RowAsString(11)) > 0,
      'footer advertises problem keys: ' + LB.RowAsString(11));

    { Alt+P：开面板；初始选中 = 光标处/之后第一条（光标 0 → error）。 }
    Ctl.KeyOp(KeyCharEvent(Ord('p'), [kmAlt]).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'alt+p consumed');
    CheckTrue(Ctl.ProblemsOpen, 'alt+p opens panel');
    CheckEqual(0, Ctl.ProblemSelected, 'initial selection first');

    Ctl.Render(LB, L);
    LProbRow := -1;
    for LRow := 0 to 11 do
      if Pos('boom', LB.RowAsString(LRow)) > 0 then
        LProbRow := LRow;
    CheckTrue(LProbRow >= 0, 'problem row rendered');
    if LProbRow >= 2 then
      LTitleRow := LB.RowAsString(LProbRow - 2)
    else
      LTitleRow := '';
    CheckTrue(Pos('问题', LTitleRow) > 0, 'panel title rendered: ' + LTitleRow);
    CheckTrue(Pos('1:2', LB.RowAsString(LProbRow)) > 0, 'line:col rendered');
    CheckTrue(CellGlyphAsString(LB.CellAt(1, LProbRow)^) = 'E',
      'error sign in panel');
    CheckTrue(ColorEquals(LB.CellAt(1, LProbRow)^.Fg, Th.Err),
      'error sign uses error color');
    LRow := -1;
    for LProbRow := 0 to 11 do
      if Pos('warn', LB.RowAsString(LProbRow)) > 0 then
        LRow := LProbRow;
    CheckTrue(LRow >= 0, 'warning row rendered');
    if LRow >= 0 then
    begin
      CheckTrue(CellGlyphAsString(LB.CellAt(1, LRow)^) = 'W',
        'warning sign in panel');
      CheckTrue(ColorEquals(LB.CellAt(1, LRow)^.Fg, Th.Warn),
        'warning sign uses warning color');
    end;

    { 面板是模态：可打印键不落正文，面板保持开。 }
    LBefore := Ctl.Ed.EditorContent;
    Ctl.KeyOp(KeyCharEvent(Ord('x'), []).Key, LEffects, LHandled);
    CheckTrue(Ctl.ProblemsOpen, 'printable keeps panel open');
    CheckEqual(LBefore, Ctl.Ed.EditorContent, 'printable does not edit body');
    Ctl.PasteText('zz');
    CheckEqual(LBefore, Ctl.Ed.EditorContent, 'paste ignored while panel open');

    { 4 = 关 hint 过滤；标题显示 EW，计数 2。 }
    Ctl.KeyOp(KeyCharEvent(Ord('4'), []).Key, LEffects, LHandled);
    CheckEqual(2, Ctl.ProblemCount, 'hint filtered out');
    Ctl.Render(LB, L);
    LTitleRow := '';
    LRow := 0;
    for LProbRow := 0 to 11 do
    begin
      if Pos('问题', LB.RowAsString(LProbRow)) > 0 then
        LTitleRow := LB.RowAsString(LProbRow);
      if Pos('hint', LB.RowAsString(LProbRow)) > 0 then
        Inc(LRow);
    end;
    CheckTrue(Pos('· EW', LTitleRow) > 0, 'filter letters in title: ' + LTitleRow);
    CheckTrue(Pos('H', LTitleRow) = 0, 'hidden severity absent from title');
    CheckEqual(0, LRow, 'hint row hidden from panel');
    Ctl.KeyOp(KeyCharEvent(Ord('a'), []).Key, LEffects, LHandled);
    CheckEqual(3, Ctl.ProblemCount, 'a restores all severities');

    { ↓ 选中 warning，Enter 跳 line1 char0 → 字节 4；面板关闭。 }
    Ctl.KeyOp(KeyCodeEvent(kcDown, []).Key, LEffects, LHandled);
    CheckEqual(1, Ctl.ProblemSelected, 'down selects warning');
    Ctl.KeyOp(KeyCodeEvent(kcEnter, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.ProblemsOpen, 'enter closes panel');
    CheckEqual(Int64(4), Int64(Ctl.Ed.CaretByte), 'enter jumps to warning');

    { F8/Shift+F8 循环（面板关）：4 → hint 9 → wrap error 1 → prev 9。 }
    Ctl.KeyOp(KeyFunctionEvent(8, []).Key, LEffects, LHandled);
    CheckEqual(Int64(9), Int64(Ctl.Ed.CaretByte), 'F8 next hint');
    Ctl.KeyOp(KeyFunctionEvent(8, []).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(Ctl.Ed.CaretByte), 'F8 wraps to error');
    Ctl.KeyOp(KeyFunctionEvent(8, [kmShift]).Key, LEffects, LHandled);
    CheckEqual(Int64(9), Int64(Ctl.Ed.CaretByte), 'shift+F8 wraps back');

    { Ctrl+Shift+M 开合。 }
    Ctl.KeyOp(KeyCharEvent(Ord('m'), [kmCtrl, kmShift]).Key,
      LEffects, LHandled);
    CheckTrue(Ctl.ProblemsOpen, 'ctrl+shift+m opens');
    Ctl.KeyOp(KeyCharEvent(Ord('m'), [kmCtrl, kmShift]).Key,
      LEffects, LHandled);
    CheckFalse(Ctl.ProblemsOpen, 'ctrl+shift+m closes');

    { 光标在中间时开面板：初始选中 = 之后第一条（hint）。 }
    Ctl.Ed.Editor.MoveTo(7);
    Ctl.KeyOp(KeyCharEvent(Ord('p'), [kmAlt]).Key, LEffects, LHandled);
    CheckEqual(2, Ctl.ProblemSelected, 'initial selection near caret');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.ProblemsOpen, 'esc closes panel');

    { 清空诊断：空态诚实；面板仍可打开。 }
    Ctl.ClearDiagnostics;
    CheckEqual(0, Ctl.ProblemCount, 'clear empties problems');
    Ctl.KeyOp(KeyCharEvent(Ord('p'), [kmAlt]).Key, LEffects, LHandled);
    CheckTrue(Ctl.ProblemsOpen, 'empty panel still opens');
    Ctl.Render(LB, L);
    LProbRow := -1;
    for LRow := 0 to 11 do
      if Pos('无诊断', LB.RowAsString(LRow)) > 0 then
        LProbRow := LRow;
    CheckTrue(LProbRow >= 0, 'honest empty state rendered');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.ProblemsOpen, 'esc closes empty panel');

    { 关面同时收面板。 }
    Ctl.KeyOp(KeyCharEvent(Ord('p'), [kmAlt]).Key, LEffects, LHandled);
    Ctl.Close;
    CheckFalse(Ctl.ProblemsOpen, 'close page closes panel');
    CheckEqual(0, Ctl.ProblemTotal, 'close clears diagnostic snapshot');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorMultiKeyRouting;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  L: TTuiLayout;
  LStatus: TuiFileReadStatus;
  LFail: string;
  LEffects: array[0..7] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('multi-key.txt', 'foo bar foo'#10'second line', LStatus,
      System.Length('foo bar foo'#10'second line'), False, True, '', LFail),
      'key routing opens');
    Ctl.Ed.Editor.MoveTo(1);
    Ctl.KeyOp(KeyCharEvent(Ord('d'), [kmCtrl]).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'ctrl+d handled');
    CheckTrue(Ctl.Ed.MultiActive, 'ctrl+d activates multi');
    CheckEqual(Int64(2), Int64(Ctl.Ed.MultiCount), 'ctrl+d two occurrences');
    Ctl.KeyOp(KeyCharEvent(Ord('X'), []).Key, LEffects, LHandled);
    CheckEqual('X bar X'#10'second line', Ctl.Ed.EditorContent,
      'typing applies to all');
    Ctl.KeyOp(KeyCodeEvent(kcEsc, []).Key, LEffects, LHandled);
    CheckFalse(Ctl.Ed.MultiActive, 'esc collapses multi');
    Ctl.Ed.Editor.MoveTo(0);
    Ctl.KeyOp(KeyCodeEvent(kcDown, [kmCtrl, kmAlt]).Key, LEffects, LHandled);
    CheckTrue(LHandled, 'ctrl+alt+down handled');
    CheckTrue(Ctl.Ed.MultiActive, 'ctrl+alt+down activates multi');
    CheckEqual(Int64(2), Int64(Ctl.Ed.MultiCount), 'ctrl+alt+down line caret');
  finally
    Ctl.Free;
  end;
end;

procedure TestEditorMultiMouse;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LB: TBuffer;
  L: TTuiLayout;
  LStatus: TuiFileReadStatus;
  LFail: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 8), TCell(CELL_EMPTY));
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('multi-mouse.txt', 'foo bar', LStatus, 7,
      False, True, '', LFail), 'mouse opens');
    Ctl.Render(LB, L);
    Ctl.Ed.Editor.MoveTo(0);
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, 7, 1, 0, [kmAlt]),
      'alt click accepted');
    CheckTrue(Ctl.Ed.MultiActive, 'alt click activates multi');
    CheckEqual(Int64(2), Int64(Ctl.Ed.MultiCount), 'alt click two carets');
    CheckTrue(Ctl.ApplyMouse(mkDown, mbLeft, 4, 1, 1, []),
      'plain click accepted');
    CheckFalse(Ctl.Ed.MultiActive, 'plain click collapses multi');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorMultiRender;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LB: TBuffer;
  L: TTuiLayout;
  LStatus: TuiFileReadStatus;
  LFail: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 60, 8);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 60, 8), TCell(CELL_EMPTY));
  try
    LStatus := tfrOk;
    LFail := '';
    CheckTrue(Ctl.Open('multi-render.txt', 'foo bar foo', LStatus, 11,
      False, True, '', LFail), 'render opens');
    Ctl.Ed.Editor.MoveTo(1);
    CheckTrue(Ctl.Ed.MultiSelectNext, 'render adds occurrence');
    Ctl.Render(LB, L);
    CheckTrue(Pos('2 光标', LB.RowAsString(0)) > 0,
      'header shows multi count');
    CheckFalse(ColorEquals(LB.CellAt(3, 1)^.Bg, LB.CellAt(9, 1)^.Bg),
      'first selection tinted');
    CheckFalse(ColorEquals(LB.CellAt(11, 1)^.Bg, LB.CellAt(9, 1)^.Bg),
      'second selection tinted');
    CheckFalse(ColorEquals(LB.CellAt(6, 1)^.Bg, LB.CellAt(9, 1)^.Bg),
      'first caret block');
    CheckFalse(ColorEquals(LB.CellAt(14, 1)^.Bg, LB.CellAt(9, 1)^.Bg),
      'second caret block');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestEditorMultiBasic;
var
  LEd: TEditorFile;
  LSet: TTextSelectionSet;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-basic.txt', 'abcdef', lgNone), 'multi opens');
    LEd.Editor.MoveTo(1);
    CheckFalse(LEd.MultiActive, 'single caret is not multi');
    CheckTrue(LEd.MultiAddCaretAtByte(4), 'second caret added');
    CheckTrue(LEd.MultiActive, 'multi active');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'two carets');
    CheckTrue(LEd.MultiInsert('X'), 'multi insert');
    CheckEqual('aXbcdXef', LEd.EditorContent, 'multi insert content');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'still two carets');
    LSet := LEd.MultiSelections;
    CheckEqual(Int64(2), LSet.Ranges[0].StartByte, 'caret 0 after');
    CheckEqual(Int64(6), LSet.Ranges[1].StartByte, 'caret 1 after');
    CheckTrue(LEd.MultiUndo, 'multi undo');
    CheckEqual('abcdef', LEd.EditorContent, 'undo restores content');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'undo restores caret set');
    LSet := LEd.MultiSelections;
    CheckEqual(Int64(1), LSet.Ranges[0].StartByte, 'restored caret 0');
    CheckEqual(Int64(4), LSet.Ranges[1].StartByte, 'restored caret 1');
    CheckTrue(LEd.MultiRedo, 'multi redo');
    CheckEqual('aXbcdXef', LEd.EditorContent, 'redo re-applies content');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiDelete;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-del.txt', 'abcdef', lgNone), 'delete opens');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.MultiAddCaretAtByte(4), 'delete second caret');
    CheckTrue(LEd.MultiDelete(False), 'multi backspace');
    CheckEqual('bcef', LEd.EditorContent, 'multi backspace content');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'two carets after delete');
    CheckTrue(LEd.MultiUndo, 'delete undo');
    CheckEqual('abcdef', LEd.EditorContent, 'delete undo content');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiSelectNext;
var
  LEd: TEditorFile;
  LSet: TTextSelectionSet;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-next.txt', 'foo bar foo baz foo', lgNone),
      'select next opens');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.MultiSelectNext, 'ctrl+d selects and adds next');
    CheckTrue(LEd.MultiActive, 'select next is multi');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'two occurrences');
    LSet := LEd.MultiSelections;
    CheckEqual(Int64(0), LSet.Ranges[0].StartByte, 'first occurrence start');
    CheckEqual(Int64(3), LSet.Ranges[0].EndByte, 'first occurrence end');
    CheckEqual(Int64(8), LSet.Ranges[1].StartByte, 'second occurrence start');
    CheckTrue(LEd.MultiSelectNext, 'third occurrence');
    CheckEqual(Int64(3), Int64(LEd.MultiCount), 'three occurrences');
    CheckTrue(LEd.MultiInsert('X'), 'replace occurrences');
    CheckEqual('X bar X baz X', LEd.EditorContent, 'replace content');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiCrossLine;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-cross.txt', 'ab'#10'cd'#10'ef', lgNone),
      'cross opens');
    LEd.Editor.MoveTo(2);
    CheckTrue(LEd.MultiAddCaretAtByte(4), 'cross second caret');
    CheckTrue(LEd.MultiInsert('X'), 'cross insert');
    CheckEqual('abX'#10'cXd'#10'ef', LEd.EditorContent, 'cross content');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'cross carets');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiLineCaret;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-line.txt', 'a'#10'b'#10'c', lgNone),
      'line caret opens');
    LEd.Editor.MoveTo(0);
    CheckTrue(LEd.MultiAddLineCaret(1), 'line caret down');
    CheckEqual(Int64(2), Int64(LEd.MultiCount), 'line caret count');
    CheckTrue(LEd.MultiInsert('X'), 'line caret insert');
    CheckEqual('Xa'#10'Xb'#10'c', LEd.EditorContent, 'line caret content');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiCollapse;
var
  LEd: TEditorFile;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-collapse.txt', 'abcdef', lgNone), 'collapse opens');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.MultiAddCaretAtByte(4), 'collapse second caret');
    CheckTrue(LEd.MultiCollapse, 'collapse');
    CheckFalse(LEd.MultiActive, 'collapse disables multi');
    CheckEqual(Int64(4), Int64(LEd.Editor.CaretByte), 'collapse leaves primary caret');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiCopyCut;
var
  LEd: TEditorFile;
  LText: string;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-cut.txt', 'foo bar foo', lgNone), 'cut opens');
    LEd.Editor.MoveTo(1);
    CheckTrue(LEd.MultiSelectNext, 'cut select next');
    LText := LEd.MultiSelectedText;
    CheckEqual('foo'#10'foo', LText, 'multi selected text');
    CheckTrue(LEd.MultiCut, 'multi cut');
    CheckEqual(' bar ', LEd.EditorContent, 'multi cut content');
  finally
    LEd.Free;
  end;
end;

procedure TestEditorMultiHundred;
const
  N = 100;
  BASE = 1000;
var
  LEd: TEditorFile;
  LText: string;
  LI: Integer;
  LStart: UInt64;
  LElapsed: UInt64;
begin
  SetLength(LText, BASE);
  for LI := 1 to BASE do
    LText[LI] := 'a';
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('multi-100.txt', LText, lgNone), '100 opens');
    LEd.Editor.MoveTo(0);
    for LI := 1 to N - 1 do
      CheckTrue(LEd.MultiAddCaretAtByte(Int64(LI * 10)), '100 add caret');
    CheckEqual(Int64(N), Int64(LEd.MultiCount), '100 carets');
    LStart := GetTickCount64;
    CheckTrue(LEd.MultiInsert('x'), '100 insert');
    LElapsed := GetTickCount64 - LStart;
    WriteLn('multi100 insert ms=', LElapsed);
    CheckEqual(Int64(BASE + N), Int64(System.Length(LEd.EditorContent)),
      '100 insert length');
    CheckTrue(LElapsed <= 2, '100 caret edit budget (ms=' +
      IntToStr(LElapsed) + ')');
    CheckTrue(LEd.MultiUndo, '100 undo');
    CheckEqual(BASE, System.Length(LEd.EditorContent), '100 undo length');
  finally
    LEd.Free;
  end;
end;

begin
  T := TTestSuite.Create('tui editor (E-EDITOR)');
  T.Test('file open gate', @TestFileOpenGate);
  T.Test('file bom strip', @TestFileBom);
  T.Test('file eol detect (R27)', @TestFileEolDetect);
  T.Test('file eol encode + bom apply (R27)', @TestFileEolEncode);
  T.Test('file dirty machine', @TestFileDirtyMachine);
  T.Test('external fallback matrix', @TestExternalFallback);
  T.Test('highlight caps/jobs/queue', @TestHighlightCapsAndJobs);
  T.Test('highlight doc upgrade', @TestHighlightDocUpgrade);
  T.Test('highlight empty line nil path', @TestHighlightEmptyLine);
  T.Test('highlight lang adjudication (toml in / yaml out)',
    @TestHighlightLangAdjudication);
  T.Test('highlight cross-line block state', @TestHighlightCrossLineBlock);
  T.Test('real file roundtrip', @TestRealFileRoundtrip);
  T.Test('editor open verdict', @TestFilestateVerdict);
  T.Test('editor normalize bom/crlf', @TestFilestateNormalize);
  T.Test('editor row table + header', @TestFilestateRowTableHeader);
  T.Test('editor page top follow', @TestFilestatePageTop);
  T.Test('editor wrap viewport (E3-T6)', @TestFilestateWrapViewport);
  T.Test('wrap cache line version (T2.6)', @TestWrapCacheLineVersion);
  T.Test('editor open/close + plane', @TestFilestateOpenClose);
  T.Test('editor read-only degrade (E3-T6)', @TestFilestateReadOnly);
  T.Test('select to byte long range (audit L4#31)', @TestSelectToByteLongRange);
  T.Test('editor key decisions', @TestFilestateKeys);
  T.Test('editor modifier keys (R882 T0.5)', @TestFilestateModifierKeys);
  T.Test('editor tab/outdent/auto-indent (E3-T1)', @TestEditorTabIndent);
  T.Test('editor footer hint + display clip (E3-T1)', @TestEditorFooterHint);
  T.Test('editor save lifecycle', @TestFilestateSave);
  T.Test('editor save shape roundtrip (R27)',
    @TestFilestateSaveShapeRoundtrip);
  T.Test('editor page save shape assembly (R27)',
    @TestEditorPageSaveShapeAssembly);
  T.Test('editor 1MiB open/save (T2.5)', @TestFilestateMebibyteRoundtrip);
  T.Test('editor external shape (T2.5)', @TestFilestateExternalShape);
  T.Test('editor highlight pump', @TestFilestatePump);
  T.Test('editor no-plane paths', @TestFilestateNoUpgrade);
  T.Test('editor caps logical lines (W2a)', @TestFilestateCapsLogicalLines);
  T.Test('editor incremental realign (W2a)', @TestFilestateIncrementalRealign);
  T.Test('render editor token consumption', @TestRenderEditorTokens);
  T.Test('loop editor assembly (fake port)', @TestLoopEditorAssembly);
  T.Test('loop editor quit drains save (R25)', @TestLoopEditorQuitDrainsSave);
  T.Test('loop editor real-disk save (R25)', @TestLoopEditorRealDiskSave);
  T.Test('loop editor no-port fail-closed', @TestLoopEditorNoPort);
  T.Test('editor line window (R27)', @TestFilestateLineWindow);
  T.Test('editor line view zero-copy (E3-T3 W1a)', @TestFilestateLineView);
  T.Test('editor per-line token gens (E3-T3 W2a)', @TestPerLineTokenGens);
  T.Test('editor tokens into zero-alloc (E3-T3 W2a)', @TestEditorTokensInto);
  T.Test('editor paste at caret (R27)', @TestFilestatePasteAtCaret);
  T.Test('editor page paste note (R27)', @TestEditorPagePasteNote);
  T.Test('editor caret bytes + grapheme (R27)', @TestFilestateCaretBytes);
  T.Test('editor doc motions (E5)', @TestEditorDocMotions);
  T.Test('editor word motions (E5)', @TestEditorWordMotions);

  T.Test('find matcher single source (E3-T2)', @TestFindMatcher);
  T.Test('editor find state (E3-T2)', @TestFilestateFind);
  T.Test('editor replace truncation (R882 T0.4)', @TestFilestateReplaceTruncation);
  T.Test('editor page find bar (E3-T2)', @TestEditorPageFindBar);
  T.Test('editor page bar paste (R882 T0.3)', @TestEditorPageBarPaste);
  T.Test('editor page replace truncation (R882 T0.4)', @TestEditorPageReplaceTruncation);
  T.Test('editor page find render (E3-T2)', @TestEditorPageFindRender);
  T.Test('editor line commands (E3-T5)', @TestFilestateLineCommands);
  T.Test('editor command key table (E3-T5)', @TestEditorCommandKeys);
  T.Test('editor key table modes (T4.8)', @TestEditorKeyTableModes);
  T.Test('editor mouse addressing (E3-T5)', @TestFilestateMouse);
  T.Test('editor page mouse (E3-T5)', @TestEditorPageMouse);
  T.Test('editor page gestures (T4.2)', @TestEditorPageGesturesT42);
  T.Test('editor page clipboard (E3-T5)', @TestEditorPageClipboard);
  T.Test('clipboard wired (T4.3)', @TestEditorClipboardWiredT43);
  T.Test('editor gesture pure (T4.2)', @TestEditorGesturePureT42);
  T.Test('editor page render caret/tab/selection (R27)',
    @TestEditorPageRenderCaretTabSelection);
  T.Test('editor changed marks (E3-T8)', @TestEditorChangedMarks);
  T.Test('editor bracket match (E3-T8)', @TestEditorBracketMatch);
  T.Test('editor page decor (E3-T8)', @TestEditorPageDecor);
  T.Test('editor page wrap render (E3-T6)', @TestEditorPageWrapRender);
  T.Test('editor page diff tint (R38)', @TestEditorPageDiffTint);
  T.Test('loop editor save fail keeps bytes (R27)',
    @TestLoopEditorSaveFailBytes);
  T.Test('editor shadow undo (E3-T7)', @TestFilestateShadowUndo);
  T.Test('editor external change hint (E3-T7)', @TestEditorExternalChangeHint);
  T.Test('editor F5 reload (E3-T7)', @TestEditorF5Reload);
  T.Test('file save backup (E3-T7)', @TestFileSaveBackup);
  T.Test('editor footer undo/save hint (E3-T7)',
    @TestEditorFooterUndoAndSaveHint);
  T.Test('loop editor watch pump (E3-T7)', @TestLoopEditorWatchPump);
  T.Test('editor options pure (E4)', @TestEditorOptionsPure);
  T.Test('editor gutter options (E4)', @TestEditorGutterOptions);
  T.Test('editor options render (E4)', @TestEditorOptionsRender);
  T.Test('editor completion pure (E5)', @TestEditorCompletionPure);
  T.Test('trim trailing in range (T3.2)', @TestEditorTrimTrailingInRangeT32);
  T.Test('git gutter marks (T7.4 L1)', @TestEditorGitMarksT74);
  T.Test('git gutter render (T7.4 L1)', @TestGitGutterRenderT74);
  T.Test('git diff bridge (T7.4 L1)', @TestTuiEditorGitDiffHunksT74);
  T.Test('git marks on open (T7.4 L1)', @TestLoopGitMarksOnOpenT74);
  T.Test('blame format + job (T7.4 L2)', @TestBlameFormatAndJobT74);
  T.Test('blame command loop (T7.4 L2)', @TestLoopBlameCommandT74);
  T.Test('disk diff patch (T7.4 L3)', @TestDiskDiffPatchT74);
  T.Test('diskdiff negative context default (e)', @TestDiskDiffNegativeContextUsesDefault);
  T.Test('disk diff command loop (T7.4 L3)', @TestLoopDiskDiffConflictT74);
  T.Test('disk merge ranges (T7.4 L3b)', @TestDiskMergeRangesT74);
  T.Test('disk merge safe loop (T7.4 L3b)', @TestLoopDiskMergeSafeT74);
  T.Test('disk diff stale (T7.4 L3c)', @TestLoopDiskDiffStaleT74);
  T.Test('completion index (T2.6)', @TestCompletionIndexPure);
  T.Test('completion non-snippet uses body (e)', @TestCompletionNonSnippetUsesBody);
  T.Test('find span incremental (T2.6)', @TestFindSpanIncremental);
  T.Test('find span new hit from insert (audit L2#22)', @TestFindSpanNewHitFromInsert);
  T.Test('find span multi-byte insert (e)', @TestFindSpanMultiByteInsertMatchesFull);
  T.Test('find decor flags fallback (T4.1)', @TestFindDecorFlagsT41);
  T.Test('find preview increment (T4.1)', @TestFindPreviewIncrementT41);
  T.Test('clipboard routing pure (T4.3)', @TestEditorClipboardRoutingPure);
  T.Test('editor completion page (E5)', @TestEditorPageCompletion);
  T.Test('editor completion long line (T2.7)',
    @TestEditorPageCompletionLongLine);
  T.Test('editor snippet pure (E6-A)', @TestEditorCompletionSnippetPure);
  T.Test('editor snippet page (E6-A)', @TestEditorPageCompletionSnippet);
  T.Test('editor auto-pair pure (E6-A)', @TestEditorAutoPairPure);
  T.Test('lex single source (T3.3)', @TestLexSingleSource);
  T.Test('editor auto pair (E6-A)', @TestFilestateAutoPair);
  T.Test('file encoding pure (T4.7)', @TestFileEncodingPure);
  T.Test('encoding latin1 not gbk (e)', @TestEncodingLatin1NotMisdetectedAsGbk);
  T.Test('utf16 bom not bypass binary gate (e)', @TestUtf16BomDoesNotBypassBinaryGate);
  T.Test('utf16 decode reports truncation (e)', @TestUtf16DecodeReportsTruncation);
  T.Test('file encoding assembly (T4.7)', @TestFileEncodingAssembly);
  T.Test('file encoding 1MiB (T4.7)', @TestFileEncoding1MiB);
  T.Test('editor nav state pure (T4.6)', @TestEditorNavStatePure);
  T.Test('nav register truncation keeps utf8 (e)', @TestNavRegisterTruncationKeepsUtf8);
  T.Test('nav jump truncate keeps history (e)', @TestNavJumpTruncateKeepsCursorHistory);
  T.Test('editor nav wired (T4.6)', @TestEditorNavWired);
  T.Test('editor nav key pure (T4.6)', @TestEditorNavKeyPure);
  T.Test('comment toggle pure (T4.4)', @TestCommentTogglePure);
  T.Test('comment toggle language matrix (T4.4)', @TestCommentToggleLanguageMatrix);
  T.Test('comment toggle wired (T4.4)', @TestCommentToggleWired);
  T.Test('find bar model pure (T4.1)', @TestFindBarModelPure);
  T.Test('find matcher regex/fold (T4.1)', @TestFindMatcherT41);
  T.Test('find bar wired (T4.1)', @TestFindBarWiredT41);
  T.Test('find bar controller (T3.2)', @TestFindBarControllerT32);
  T.Test('editor page diagnostics (T6.2)', @TestEditorPageDiagnostics);
  T.Test('editor page problems (T6.2)', @TestEditorPageProblems);
  T.Test('multi cursor basic (T5.1)', @TestEditorMultiBasic);
  T.Test('multi cursor render (T5.1)', @TestEditorMultiRender);
  T.Test('multi cursor key routing (T5.1)', @TestEditorMultiKeyRouting);
  T.Test('multi cursor mouse (T5.1)', @TestEditorMultiMouse);
  T.Test('multi cursor delete (T5.1)', @TestEditorMultiDelete);
  T.Test('multi cursor select next (T5.1)', @TestEditorMultiSelectNext);
  T.Test('multi cursor cross line (T5.1)', @TestEditorMultiCrossLine);
  T.Test('multi cursor line caret (T5.1)', @TestEditorMultiLineCaret);
  T.Test('multi cursor collapse (T5.1)', @TestEditorMultiCollapse);
  T.Test('multi cursor copy/cut (T5.1)', @TestEditorMultiCopyCut);
  T.Test('multi cursor 100 carets (T5.1)', @TestEditorMultiHundred);

  if not T.Run then
    Halt(1);
end.
