program test_editor_commands;

{**
 * T6.3 B2 — 命令面板接入编辑器 LSP 命令门测（纯层，零 IO/线程）。
 *
 * 覆盖：
 *   ① 目录元数据：3 项、字段完整、/editor.* 前缀、sgView 组；
 *   ② 判定单源：TuiIsEditorLspCommand 对 5 项真（3 动作 + 2 开关）、对 agent 命令假；
 *   ③ 派发判据：TuiCommandDispatchOf 三态（editorLsp/slash/none）；
 *   ④ 注册集成：经 SlashRegister 注入既有 TSlashRegistry → TuiCommandSet
 *      **同一目录**包含 3 项（零第二套注册表）；
 *   ⑤ 过滤：TuiCommandFiltered 能按 'editor' 命中且保持目录顺序；
 *   ⑥ 不污染 slash 单元：TuiSlashCommands 仍是 27 项（R-B37 加 /permissions，
 *      T-31 加 /workflow；未改内置表结构，只加一行）。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.app,
  code888.tui.slash,
  code888.tui.session.picker,
  code888.tui.session.commands,
  code888.tui.session.keyroute,
  code888.tui.session.state;

{ ── ① 目录元数据 ── }

procedure TestCatalogue;
var
  C: TuiCommandMetaArray;
  LI: Integer;
begin
  C := TuiEditorLspCommands;
  CheckEqual(20, System.Length(C), '20 editor commands (+4 look +aiPatch +2 diag +blame +diskDiff +mergeDisk)');
  for LI := 0 to System.Length(C) - 1 do
  begin
    CheckTrue(System.Length(C[LI].Name) > 0, 'name present');
    CheckTrue(System.Copy(C[LI].Name, 1, 8) = '/editor.',
      'name has /editor. prefix');
    CheckTrue(System.Length(C[LI].Icon) > 0, 'icon present');
    CheckTrue(System.Length(C[LI].Desc) > 0, 'desc present');
    CheckEqual(Int64(Ord(sgView)), Int64(Ord(C[LI].Group)),
      'group is sgView');
  end;
  { 目录序 = 输「LSP」后 Enter 的默认动作：两个前置开关必须在最前。 }
  CheckEqual('/editor.lspToggle', C[0].Name,
    'LSP toggle first (Enter default action)');
  CheckEqual('/editor.aiPatch', C[14].Name,
    'T7.1 L2 patch review command registered last');
  CheckTrue(TuiIsEditorLspCommand('/editor.aiPatch'),
    'aiPatch is dispatchable through the editor command path');
  CheckEqual('/editor.aiDiagExplain', C[15].Name,
    'T7.3 diag explain registered');
  CheckEqual('/editor.aiDiagFix', C[16].Name,
    'T7.3 diag fix registered');
  CheckTrue(TuiIsEditorLspCommand('/editor.aiDiagFix'),
    'diag fix dispatchable');
  CheckEqual('/editor.semanticsToggle', C[1].Name,
    'semantics toggle second');
  CheckEqual('/editor.codeAction', C[2].Name, 'codeAction name');
  CheckEqual('/editor.format', C[3].Name, 'format name');
  CheckEqual('/editor.trimTrailing', C[4].Name, 'trim name');
  CheckEqual('/editor.recoverApply', C[5].Name, 'recover name');
  CheckEqual('/editor.recoverDiscard', C[6].Name, 'discard name');
  CheckEqual('/editor.aiExplain', C[7].Name, 'ai explain name');
  CheckEqual('/editor.aiTest', C[8].Name, 'ai test name');
  CheckEqual('/editor.aiRewrite', C[9].Name, 'ai rewrite name');
  CheckEqual('/editor.toggleEolMarks', C[10].Name, 'toggle eol name');
  CheckEqual('/editor.toggleCursorLine', C[11].Name, 'toggle cursorline name');
  CheckEqual('/editor.toggleLineNumbers', C[12].Name, 'toggle linenumbers name');
  CheckEqual('/editor.cycleColorColumn', C[13].Name, 'cycle colorcolumn name');
end;

{ ── ② 判定单源 ── }

procedure TestPredicate;
begin
  CheckTrue(TuiIsEditorLspCommand('/editor.codeAction'), 'codeAction is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.format'), 'format is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.trimTrailing'), 'trim is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.lspToggle'), 'lsp toggle is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.semanticsToggle'),
    'semantics toggle is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.recoverApply'),
    'recover is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.recoverDiscard'),
    'discard is editor');
  CheckTrue(TuiIsEditorLspCommand('/editor.aiExplain'),
    'ai explain is editor');
  CheckFalse(TuiIsEditorLspCommand('/quit'), 'agent slash not editor');
  CheckFalse(TuiIsEditorLspCommand('/review'), 'review not editor');
  CheckFalse(TuiIsEditorLspCommand(''), 'empty not editor');
  CheckFalse(TuiIsEditorLspCommand('/editor.unknown'), 'unknown prefix not editor');
end;

{ ── ③ 派发判据 ── }

procedure TestDispatch;
var
  LD: TTuiCommandDispatch;
  LPayload: string;
begin
  CheckEqual(Int64(Ord(tcdEditorLsp)),
    Int64(Ord(TuiCommandDispatchOf('/editor.codeAction'))),
    'codeAction -> editorLsp');
  CheckEqual(Int64(Ord(tcdEditorLsp)),
    Int64(Ord(TuiCommandDispatchOf('/editor.format'))),
    'format -> editorLsp');
  CheckEqual(Int64(Ord(tcdEditorLsp)),
    Int64(Ord(TuiCommandDispatchOf('/editor.trimTrailing'))),
    'trim -> editorLsp');
  CheckEqual(Int64(Ord(tcdSlash)),
    Int64(Ord(TuiCommandDispatchOf('/quit'))), 'quit -> slash');
  CheckEqual(Int64(Ord(tcdSlash)),
    Int64(Ord(TuiCommandDispatchOf('/review'))), 'review -> slash');
  CheckEqual(Int64(Ord(tcdNone)),
    Int64(Ord(TuiCommandDispatchOf(''))), 'empty -> none');
  CheckEqual(Int64(Ord(tcdNone)),
    Int64(Ord(TuiCommandDispatchOf('plain'))), 'no slash -> none');
  { keyroute Enter 用的同一个装配级判据也要绿（与门测共用单源）。 }
  TuiCommandEnterDispatch('/editor.format', LD, LPayload);
  CheckEqual(Int64(Ord(tcdEditorLsp)), Int64(Ord(LD)),
    'EnterDispatch: format -> editorLsp');
  CheckEqual('/editor.format', LPayload, 'EnterDispatch payload = command name');
  TuiCommandEnterDispatch('/quit', LD, LPayload);
  CheckEqual(Int64(Ord(tcdSlash)), Int64(Ord(LD)),
    'EnterDispatch: quit -> slash');
  CheckEqual('', LPayload, 'EnterDispatch slash has no editor payload');
end;

{ ── ④ 注册集成（单源） ── }

procedure TestRegistryIntegration;
var
  R: TSlashRegistry;
  C: TuiCommandMetaArray;
  E: TuiCommandMetaArray;
  LI, LFound: Integer;
begin
  R := SlashRegistryInit;
  { 用**装配级** helper（session.pas 构造时调的同一个），而不是门测自己
    手写注册循环——否则「session 没注册」的破坏门测看不出（负控已指出）。 }
  C := TuiCommandCatalogueWithEditor(R);
  E := TuiEditorLspCommands;
  { 重复注册必须被 SlashRegister 拒绝（守门，不产生重复目录项）。 }
  CheckFalse(SlashRegister(R, E[0]), 'duplicate registration refused');
  CheckEqual(27 + 20, System.Length(C), 'catalogue = 27 builtin + 20 editor');
  LFound := 0;
  for LI := 0 to System.Length(C) - 1 do
    if TuiIsEditorLspCommand(C[LI].Name) then
      Inc(LFound);
  CheckEqual(20, LFound, 'exactly 20 editor commands in one catalogue');
  { 既有内置命令仍在（目录不是被替换，是追加）。 }
  CheckTrue(SlashLookup(R, '/quit') >= 0, 'builtin /quit still present');
end;

{ ── ⑤ 过滤 ── }

procedure TestFilter;
var
  R: TSlashRegistry;
  C: TuiCommandMetaArray;
  Idx: TSessionPickerIndexArray;
  LI, LFound: Integer;
begin
  R := SlashRegistryInit;
  C := TuiCommandCatalogueWithEditor(R);
  Idx := TuiCommandFiltered(C, 'editor');
  CheckTrue(System.Length(Idx) >= 20, 'filter "editor" finds all 20');
  LFound := 0;
  for LI := 0 to System.Length(Idx) - 1 do
    if TuiIsEditorLspCommand(C[Idx[LI]].Name) then
      Inc(LFound);
  CheckEqual(20, LFound, 'all 20 present in filtered view');
  { 真 PTY 实测回归：输「LSP」后默认选中第 0 项，按 Enter 必须执行
    **LSP 开关**而不是 codeAction。目录序 = 默认动作，钉死这个不变量。 }
  Idx := TuiCommandFiltered(C, 'LSP');
  CheckTrue(System.Length(Idx) >= 1, 'LSP filter non-empty');
  CheckEqual('/editor.lspToggle', C[Idx[0]].Name,
    'first LSP match is the toggle (Enter default action)');
  { 目录顺序保持：过滤后下标递增。 }
  for LI := 1 to System.Length(Idx) - 1 do
    CheckTrue(Idx[LI] > Idx[LI - 1], 'filtered indices stay in catalogue order');
  { T6 UI 可开：中文描述也参与 fuzzy，用户不必记 /editor.* 内部名。 }
  Idx := TuiCommandFiltered(C, '开关');
  LFound := 0;
  for LI := 0 to System.Length(Idx) - 1 do
    if (C[Idx[LI]].Name = '/editor.lspToggle') or
      (C[Idx[LI]].Name = '/editor.semanticsToggle') then
      Inc(LFound);
  CheckEqual(2, LFound, 'filter "开关" finds both toggles by description');
  Idx := TuiCommandFiltered(C, '语义');
  CheckTrue(System.Length(Idx) >= 1,
    'filter "语义" finds semantics toggle by description');
  Idx := TuiCommandFiltered(C, 'zzzznomatch');
  CheckEqual(0, System.Length(Idx), 'no match -> empty');
end;

{ ── ⑤b 装配路径：keyroute 的 Enter 分流出口（可直测薄方法） ── }

procedure TestKeyRouteEnterEffect;
var
  KR: TKeyRouteCtl;
  E: TTuiEffect;
  LN: Integer;
  LState: TTuiState;
  LCmds: TuiCommandMetaArray;
begin
  { CommandEnterEffectFor 只用纯判定，不碰任何装配字段；以全 nil 构造直测。 }
  LCmds := TuiEditorLspCommands;
  KR := TKeyRouteCtl.Create(@LState, nil, nil, nil, nil, nil, LCmds,
    nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil);
  try
    LN := KR.CommandEnterEffectFor('/editor.codeAction', E);
    CheckEqual(1, LN, 'editor command yields one effect');
    CheckEqual(Int64(Ord(efEditorLspCommand)), Int64(Ord(E.Kind)),
      'effect kind is efEditorLspCommand');
    CheckEqual('/editor.codeAction', E.Payload, 'payload is command name');

    LN := KR.CommandEnterEffectFor('/editor.format', E);
    CheckEqual(1, LN, 'format yields one effect');
    CheckEqual('/editor.format', E.Payload, 'format payload');

    LN := KR.CommandEnterEffectFor('/editor.trimTrailing', E);
    CheckEqual(1, LN, 'trim yields one effect');

    { T6 UI 可开：两个开关必须走同一条编辑器 effect 链（loop 再分流）。 }
    LN := KR.CommandEnterEffectFor('/editor.lspToggle', E);
    CheckEqual(1, LN, 'lsp toggle yields one effect');
    CheckEqual('/editor.lspToggle', E.Payload, 'lsp toggle payload');
    LN := KR.CommandEnterEffectFor('/editor.semanticsToggle', E);
    CheckEqual(1, LN, 'semantics toggle yields one effect');
    CheckEqual('/editor.semanticsToggle', E.Payload,
      'semantics toggle payload');

    { agent slash 命令**不**产生编辑器 effect（仍走 SlashPush）。 }
    LN := KR.CommandEnterEffectFor('/quit', E);
    CheckEqual(0, LN, 'agent slash yields no editor effect');
    CheckEqual(Int64(Ord(efNone)), Int64(Ord(E.Kind)), 'effect stays none');

    LN := KR.CommandEnterEffectFor('', E);
    CheckEqual(0, LN, 'empty name yields no effect');
  finally
    KR.Free;
  end;
end;

{ ── ⑥ 不污染 slash 内置表 ── }

procedure TestBuiltinUntouched;
var
  C: TuiCommandMetaArray;
  LI: Integer;
  LFound: Boolean;
begin
  C := TuiSlashCommands;             { 直接取内置表，不经 registry }
  CheckEqual(27, System.Length(C), 'builtin catalogue still 27');
  LFound := False;
  for LI := 0 to System.Length(C) - 1 do
    if TuiIsEditorLspCommand(C[LI].Name) then
      LFound := True;
  CheckFalse(LFound, 'no editor command leaked into builtin table');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.session.editor.commands');
  T.Test('editor command catalogue (T6.3 B2)', @TestCatalogue);
  T.Test('editor command predicate (T6.3 B2)', @TestPredicate);
  T.Test('command dispatch decision (T6.3 B2)', @TestDispatch);
  T.Test('registry single source (T6.3 B2)', @TestRegistryIntegration);
  T.Test('command filter (T6.3 B2)', @TestFilter);
  T.Test('keyroute Enter effect (T6.3 B2)', @TestKeyRouteEnterEffect);
  T.Test('builtin slash untouched (T6.3 B2)', @TestBuiltinUntouched);
  if not T.Run then
    Halt(1);
end.
