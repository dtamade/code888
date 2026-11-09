program test_lsp_edits;

{ T6.3 L5/L6 — WorkspaceEdit → 编辑提案纯模型门测（`editor.lsp.edits`）。
  ① documentChanges 单文件：UTF-16 行列 → 字节精确、OldLen/NewText 保真；
  ② changes 形状（无 version）+ 裸 TextEdit[]（formatting）；
  ③ 多文件：文件数/编辑数统计、顺序稳定、路径解码；
  ④ 版本校验：version 匹配通过；不匹配整单拒绝（elcVersion 具名）；
     version=null 不校验；changes 无形不校验；
  ⑤ 拒绝路径：无当前文本 / 空 edits / 非数组 / 缺 range / 坏 JSON /
     顶层 error / 资源操作 / 重复文件 / 超帽 / 区间重叠；
  ⑥ 便捷函数：Visible / Title（含冲突文）/ FileEditText。
  失败即 Halt(1)。零 IO/线程/进程。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp.edits;

const
  kUriA = 'file:///w/a.pas';
  kPathA = '/w/a.pas';
  kUriB = 'file:///w/b.pas';
  kPathB = '/w/b.pas';
  { 三行文本：每行 5 字节 + LF。行 0 = `aaaaa`（0..4），行 1 = `bbbbb`（6..10）。 }
  kTextA = 'aaaaa'#10'bbbbb'#10'ccccc'#10;

type
  TLookup = class
  public
    Texts: array of record Path, Text: string; end;
    Versions: array of record Path: string; Ver: Int64; end;
    function GetText(const APath: string): string;
    function GetVersion(const APath: string): Int64;
    procedure Add(const APath, AText: string; AVer: Int64);
  end;

procedure TLookup.Add(const APath, AText: string; AVer: Int64);
var
  N: Integer;
begin
  N := System.Length(Texts);
  SetLength(Texts, N + 1);
  Texts[N].Path := APath;
  Texts[N].Text := AText;
  N := System.Length(Versions);
  SetLength(Versions, N + 1);
  Versions[N].Path := APath;
  Versions[N].Ver := AVer;
end;

function TLookup.GetText(const APath: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to System.High(Texts) do
    if Texts[I].Path = APath then
      Exit(Texts[I].Text);
end;

function TLookup.GetVersion(const APath: string): Int64;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to System.High(Versions) do
    if Versions[I].Path = APath then
      Exit(Versions[I].Ver);
end;

function DocEdits(const AUri: string; AVersion: Int64;
  const AEditsJson: string): string;
var
  LVer: string;
begin
  if AVersion < 0 then
    LVer := 'null'
  else
    LVer := IntToStr(AVersion);
  Result := '{"documentChanges":[{"textDocument":{"uri":"' + AUri +
    '","version":' + LVer + '},"edits":' + AEditsJson + '}]}';
end;

{ ── ① documentChanges 单文件 ── }

procedure TestDocumentChanges;
var
  L: TLookup;
  P: TEditorLspProposal;
  LJson: string;
begin
  L := TLookup.Create;
  try
    L.Add(kPathA, kTextA, 7);
    { 行 1 的 UTF-16 列 1..3（即 `bbb` 中的 `bb`）→ 字节 7..9 }
    LJson := DocEdits(kUriA, 7,
      '[{"range":{"start":{"line":1,"character":1},'
      + '"end":{"line":1,"character":3}},"newText":"XX"}]');
    CheckTrue(LspParseWorkspaceEdit(LJson, '', @L.GetText, @L.GetVersion, P),
      'documentChanges parsed');
    CheckEqual(1, P.FileCount, 'one file');
    CheckEqual(1, P.EditCount, 'one edit');
    CheckTrue(P.Files[0].Path = kPathA, 'path decoded');
    CheckEqual(Int64(7), P.Files[0].Version, 'version kept');
    CheckEqual(Int64(7), P.Files[0].Edits[0].StartByte, 'start byte exact');
    CheckEqual(Int64(2), P.Files[0].Edits[0].OldLen, 'old len exact');
    CheckTrue(P.Files[0].Edits[0].NewText = 'XX', 'new text kept');
    CheckTrue(EditorLspProposalVisible(P), 'proposal visible');
    CheckTrue(Pos('1 个文件', EditorLspProposalTitle(P)) > 0,
      'title has file count: ' + EditorLspProposalTitle(P));

    { 纯插入（start=end）}
    LJson := DocEdits(kUriA, 7,
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":0}},"newText":"Z"}]');
    CheckTrue(LspParseWorkspaceEdit(LJson, '', @L.GetText, @L.GetVersion, P),
      'insert parsed');
    CheckEqual(Int64(0), P.Files[0].Edits[0].StartByte, 'insert at 0');
    CheckEqual(Int64(0), P.Files[0].Edits[0].OldLen, 'insert old len 0');

    { 跨行删除（行 0 列 2 → 行 1 列 2）：字节 2..8 }
    LJson := DocEdits(kUriA, 7,
      '[{"range":{"start":{"line":0,"character":2},'
      + '"end":{"line":1,"character":2}},"newText":""}]');
    CheckTrue(LspParseWorkspaceEdit(LJson, '', @L.GetText, @L.GetVersion, P),
      'multiline parsed');
    CheckEqual(Int64(2), P.Files[0].Edits[0].StartByte, 'multiline start');
    CheckEqual(Int64(6), P.Files[0].Edits[0].OldLen, 'multiline old len');
  finally
    L.Free;
  end;
end;

{ ── ② changes / 裸 TextEdit[] ── }

procedure TestChangesAndBare;
var
  L: TLookup;
  P: TEditorLspProposal;
begin
  L := TLookup.Create;
  try
    L.Add(kPathA, kTextA, 3);
    { changes 形（无 version → 不校验，即使快照 version=3） }
    CheckTrue(LspParseWorkspaceEdit(
      '{"changes":{"' + kUriA + '":[{"range":{"start":{"line":2,"character":0},'
      + '"end":{"line":2,"character":5}},"newText":"DDDDD"}]}}',
      '', @L.GetText, @L.GetVersion, P), 'changes parsed');
    CheckEqual(1, P.FileCount, 'changes one file');
    CheckEqual(Int64(-1), P.Files[0].Version, 'changes no version');
    CheckEqual(Int64(12), P.Files[0].Edits[0].StartByte, 'changes start byte');
    CheckEqual(Int64(5), P.Files[0].Edits[0].OldLen, 'changes old len');

    { 裸 TextEdit[]（formatting result），目标由 ACurrentUri 给 }
    CheckTrue(LspParseWorkspaceEdit(
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":5}},"newText":"AAAAA"}]',
      kUriA, @L.GetText, @L.GetVersion, P), 'bare text edits parsed');
    CheckEqual(1, P.FileCount, 'bare one file');
    CheckTrue(P.Files[0].Path = kPathA, 'bare path from uri');
    CheckEqual(Int64(0), P.Files[0].Edits[0].StartByte, 'bare start');
  finally
    L.Free;
  end;
end;

{ ── ③ 多文件 ── }

procedure TestMultiFile;
var
  L: TLookup;
  P: TEditorLspProposal;
  N: Integer;
begin
  L := TLookup.Create;
  try
    L.Add(kPathA, kTextA, 1);
    L.Add(kPathB, 'xxxxx'#10, 1);
    N := 0;
    CheckTrue(LspParseWorkspaceEdit('{"documentChanges":['
      + '{"textDocument":{"uri":"' + kUriA + '","version":1},"edits":['
      + '{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"A"}]},'
      + '{"textDocument":{"uri":"' + kUriB + '","version":1},"edits":['
      + '{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"B"},'
      + '{"range":{"start":{"line":0,"character":2},'
      + '"end":{"line":0,"character":3}},"newText":"C"}]}]}',
      '', @L.GetText, @L.GetVersion, P), 'multi parsed');
    CheckEqual(2, P.FileCount, 'two files');
    CheckEqual(3, P.EditCount, 'three edits total');
    CheckTrue(P.Files[0].Path = kPathA, 'file order stable 0');
    CheckTrue(P.Files[1].Path = kPathB, 'file order stable 1');
    CheckEqual(2, System.Length(P.Files[1].Edits), 'second file edit count');
    CheckTrue(Pos('2 个文件', EditorLspProposalTitle(P)) > 0, 'title files 2');
    CheckTrue(Pos('3 处', EditorLspProposalTitle(P)) > 0, 'title edits 3');
    { FileEditText 带基名与处数 }
    CheckTrue(Pos('b.pas', EditorLspFileEditText(P.Files[1])) > 0,
      'file text basename: ' + EditorLspFileEditText(P.Files[1]));
    CheckTrue(Pos('2 处', EditorLspFileEditText(P.Files[1])) > 0,
      'file text count');
  finally
    L.Free;
  end;
end;

{ ── ④ 版本校验 ── }

procedure TestVersionGate;
var
  L: TLookup;
  P: TEditorLspProposal;
begin
  L := TLookup.Create;
  try
    L.Add(kPathA, kTextA, 5);
    { 匹配 → 通过 }
    CheckTrue(LspParseWorkspaceEdit(DocEdits(kUriA, 5,
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"A"}]'),
      '', @L.GetText, @L.GetVersion, P), 'matching version ok');

    { 不匹配 → 整单拒绝 + 具名冲突 }
    CheckFalse(LspParseWorkspaceEdit(DocEdits(kUriA, 4,
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"A"}]'),
      '', @L.GetText, @L.GetVersion, P), 'stale version rejected');
    CheckTrue(P.Conflict = elcVersion, 'conflict is version');
    CheckTrue(P.ConflictPath = kPathA, 'conflict path');
    CheckTrue(Pos('base 4', P.ConflictDetail) > 0, 'detail has base: ' +
      P.ConflictDetail);
    CheckFalse(EditorLspProposalVisible(P), 'stale not visible');
    CheckTrue(Pos('版本冲突', EditorLspProposalTitle(P)) > 0, 'title version');

    { version=null → 不校验，通过 }
    CheckTrue(LspParseWorkspaceEdit(DocEdits(kUriA, -1,
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"A"}]'),
      '', @L.GetText, @L.GetVersion, P), 'null version not checked');
    CheckEqual(Int64(-1), P.Files[0].Version, 'null kept as -1');
  finally
    L.Free;
  end;
end;

{ ── ⑤ 拒绝路径 ── }

procedure TestRejections;
var
  L: TLookup;
  P: TEditorLspProposal;
  LBig: string;
  LI: Integer;
begin
  L := TLookup.Create;
  try
    L.Add(kPathA, kTextA, 1);

    { 无当前文本 }
    CheckFalse(LspParseWorkspaceEdit(DocEdits('file:///w/unknown.pas', 1,
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"A"}]'),
      '', @L.GetText, @L.GetVersion, P), 'unknown text rejected');
    CheckTrue(P.Conflict = elcMalformed, 'unknown text malformed');

    { 空 edits }
    CheckFalse(LspParseWorkspaceEdit(DocEdits(kUriA, 1, '[]'),
      '', @L.GetText, @L.GetVersion, P), 'empty edits rejected');
    CheckTrue(P.Conflict = elcEmpty, 'empty conflict');

    { 坏 JSON }
    CheckFalse(LspParseWorkspaceEdit('not json', '', @L.GetText,
      @L.GetVersion, P), 'bad json rejected');
    CheckTrue(P.Conflict = elcMalformed, 'bad json malformed');

    { 顶层 error }
    CheckFalse(LspParseWorkspaceEdit(
      '{"error":{"code":-32601,"message":"no"}}', '', @L.GetText,
      @L.GetVersion, P), 'error payload rejected');
    CheckTrue(P.Conflict = elcMalformed, 'error malformed');

    { 资源操作不支持 }
    CheckFalse(LspParseWorkspaceEdit(
      '{"documentChanges":[{"kind":"create","uri":"file:///w/new.pas"}]}',
      '', @L.GetText, @L.GetVersion, P), 'resource op rejected');
    CheckTrue(P.Conflict = elcMalformed, 'resource malformed');

    { 重复文件 }
    CheckFalse(LspParseWorkspaceEdit('{"documentChanges":['
      + '{"textDocument":{"uri":"' + kUriA + '"},"edits":['
      + '{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"newText":"A"}]},'
      + '{"textDocument":{"uri":"' + kUriA + '"},"edits":['
      + '{"range":{"start":{"line":1,"character":0},'
      + '"end":{"line":1,"character":1}},"newText":"B"}]}]}',
      '', @L.GetText, @L.GetVersion, P), 'duplicate file rejected');
    CheckTrue(P.Conflict = elcMalformed, 'duplicate malformed');
    CheckTrue(Pos('duplicate', P.ConflictDetail) > 0, 'duplicate detail');

    { 区间重叠（行 0 列 0..3 与 2..5 重叠） }
    CheckFalse(LspParseWorkspaceEdit(DocEdits(kUriA, 1,
      '[{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":3}},"newText":"X"},'
      + '{"range":{"start":{"line":0,"character":2},'
      + '"end":{"line":0,"character":5}},"newText":"Y"}]'),
      '', @L.GetText, @L.GetVersion, P), 'overlap rejected');
    CheckTrue(P.Conflict = elcOverlap, 'overlap conflict');

    { 单文件编辑数超帽 }
    LBig := '[';
    for LI := 1 to kEditorLspEditMaxPerFile + 1 do
    begin
      if LI > 1 then
        LBig := LBig + ',';
      LBig := LBig + '{"range":{"start":{"line":0,"character":0},'
        + '"end":{"line":0,"character":0}},"newText":""}';
    end;
    LBig := LBig + ']';
    CheckFalse(LspParseWorkspaceEdit(DocEdits(kUriA, 1, LBig),
      '', @L.GetText, @L.GetVersion, P), 'too many edits rejected');
    CheckTrue(P.Conflict = elcTooManyEdits, 'too many edits conflict');
  finally
    L.Free;
  end;
end;

{ ── ⑥ 便捷函数边界 ── }

procedure TestOversizedCoordinates;
var
  L: TLookup;
  P: TEditorLspProposal;
begin
  L := TLookup.Create;
  try
    L.Add(kPathA, kTextA, 1);
    { 审计 L1#18：LSP uinteger 是 Int64，旧 Integer(AsInt) 回绕让
      line=2^32/2^31 变成 0，编辑提案会把「第 4 亿行」的修改静默应用到
      文件开头（会改坏用户数据）。必须饱和钳到文末字节。 }
    CheckTrue(LspParseWorkspaceEdit(
      '[{"range":{"start":{"line":4294967296,"character":0},'
      + '"end":{"line":4294967296,"character":0}},"newText":"X"}]',
      kUriA, @L.GetText, @L.GetVersion, P), 'huge line parsed');
    CheckTrue(P.Conflict = elcNone, 'huge line no conflict');
    CheckEqual(Int64(System.Length(kTextA)),
      P.Files[0].Edits[0].StartByte, 'huge line clamps to EOF');
    CheckTrue(LspParseWorkspaceEdit(
      '[{"range":{"start":{"line":2147483648,"character":0},'
      + '"end":{"line":2147483648,"character":0}},"newText":"X"}]',
      kUriA, @L.GetText, @L.GetVersion, P), 'int32 wrap line parsed');
    CheckEqual(Int64(System.Length(kTextA)),
      P.Files[0].Edits[0].StartByte, 'wrapped line clamps to EOF');
  finally
    L.Free;
  end;
end;

procedure TestHelpers;
var
  P: TEditorLspProposal;
begin
  P := Default(TEditorLspProposal);
  CheckFalse(EditorLspProposalVisible(P), 'default not visible');
  P.Conflict := elcEmpty;
  CheckTrue(Pos('无修改', EditorLspProposalTitle(P)) > 0, 'empty title');
  P.Conflict := elcOverlap;
  CheckTrue(Pos('重叠', EditorLspProposalTitle(P)) > 0, 'overlap title');
  P.Conflict := elcTooManyFiles;
  CheckTrue(Pos('文件过多', EditorLspProposalTitle(P)) > 0, 'files title');
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('editor.lsp.edits');
  T.Test('documentChanges bytes (T6.3 L5)', @TestDocumentChanges);
  T.Test('changes + bare edits (T6.3 L5)', @TestChangesAndBare);
  T.Test('multi file (T6.3 L5)', @TestMultiFile);
  T.Test('version gate (T6.3 L5)', @TestVersionGate);
  T.Test('rejections (T6.3 L5)', @TestRejections);
  T.Test('oversized coordinates clamp (audit L1#18)', @TestOversizedCoordinates);
  T.Test('helpers (T6.3 L5)', @TestHelpers);
  if not T.Run then
    Halt(1);
end.
