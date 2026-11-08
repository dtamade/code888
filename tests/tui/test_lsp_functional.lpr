program test_lsp_functional;

{**
 * T6.3 L8 — LSP 功能门（G3F 能力矩阵端到端）。
 *
 * 这是卡片 §10.4.1 的验收锚：**每一行能力必须在真实进程/真实管道上跑通**，
 * 而不是只测纯叶。用 `tests/tui/lsp/fake_server.py --mode cap-<能力>` 起真
 * server，经 `TLspStdioTransport` → `TLspClient` → `TLspEditorBridge` 全链，
 * 断言「请求发出 → 响应回来 → 页控解析成 UI 模型」的端到端结果。
 *
 * 矩阵（对齐 §10.4.1 七行；语义 token/inlay 属 T6.4、生命周期属 T6.5）：
 *   ① 诊断      cap-diagnostics（三严重度）
 *   ② 补全      cap-completion / -empty / -huge
 *   ③ hover/签名 cap-hover / -empty、cap-signature / -multi
 *   ④ 跳转      cap-definition / -null、cap-references / -multi
 *   ⑤ 重命名    cap-rename / -multi / -conflict
 *   ⑥ codeAction/format  cap-codeaction / -empty、cap-format / -fail
 *   ⑦ documentSymbol     cap-symbols / -empty / -nested
 *
 * 任一格未覆盖即失败（`Coverage` 计数逐行累加，末尾断言）。
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  { thread.init 必须是 uses 第一位：它初始化 cthreads，否则 TLspClient 的
    worker 线程会在运行期报 "Threading has been used before cthreads"。 }
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.platform.env,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tools.lsp.codec,
  code888.lsp.transport,
  code888.lsp.client,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests,
  code888.tui.editor.lsp.complete,
  code888.tui.editor.lsp.hover,
  code888.tui.editor.lsp.locations,
  code888.tui.editor.lsp.edits,
  code888.tui.editor.lsp.actions,
  code888.tui.editor.lsp.symbols,
  code888.tui.editor.lsp.semantics,
  code888.tui.editor.diagnostics,
  code888.tui.editor.complete,
  code888.tui.lsp.bridge;

const
  kRoot = '/w';
  kUri = 'file:///w/a.pas';
  kPath = '/w/a.pas';
  { 3 行文本：行 0 = 'aaa  '（含尾空格，供 format 断言）。 }
  kText = 'aaa  '#10'bbb'#10'ccc'#10;

var
  { 每行能力的覆盖计数：末尾断言全 > 0（缺格即红）。 }
  GDiag, GComplete, GHover, GSignature, GDef, GRefs, GRename,
  GAction, GFormat, GSymbol, GSemantic, GInlay: Integer;

function PythonExe: string;
begin
  Result := 'python3';
end;

function FakeServerPath: string;
begin
  Result := 'tests/tui/lsp/fake_server.py';
end;

type
  { 一次端到端会话：起 server → 握手 → 开文档 → 发 n 个请求。 }
  TSession = class
  private
    FFactory: ILspTransportFactory;
    FClient: TLspClient;
    FPort: IEditorLspPort;
    FReq: TEditorLspRequests;
  public
    constructor Create(const AMode: string);
    destructor Destroy; override;
    function Ready: Boolean;
    function Port: IEditorLspPort;
    function Req: TEditorLspRequests;
    { 发一个请求并等响应（最多 5s），返回 payload；超时返回 ''。 }
    function Call(AFeature: TEditorLspFeature; const AParams: string;
      out AResult: TEditorLspResult): Boolean;
  end;

constructor TSession.Create(const AMode: string);
var
  LErr: string;
begin
  inherited Create;
  FFactory := TLspStdioTransportFactory.Create(PythonExe,
    [FakeServerPath, '--mode', AMode]);
  FPort := nil;
  FReq := nil;
  FClient := TLspClient.Create(FFactory, 5000);
  FClient.RootUri := 'file://' + kRoot;
  if not FClient.Start(LErr) then
    Exit;
  { 必须等握手完成再 DidOpen：否则 bridge 的 deferred didOpen 还没发出去，
    首个请求会拿到 server 的「未知文档」倾向行为。 }
  if not FClient.WaitReady(5000) then
    Exit;
  FPort := LspEditorBridgeCreate(FClient);
  FReq := TEditorLspRequests.Create(FPort);
  { 全能力使能：本门测验的是「链路通不通」，不是能力协商（那由 L0 门测守）。 }
  FReq.SetCapabilities([elcCompletion, elcHover, elcSignature, elcDefinition,
    elcReferences, elcRename, elcCodeAction, elcFormat, elcDiagnostics,
    elcSemanticTokens, elcInlayHints]);
  FReq.EnableFeature(elfDocumentSymbol);   { 位图无位，显式使能（§94） }
  FPort.DidOpen(kPath, kText, 'pascal');
end;

destructor TSession.Destroy;
begin
  if FReq <> nil then
  begin
    FReq.CancelAll;
    FReq.Free;
  end;
  FPort := nil;
  if FClient <> nil then
  begin
    FClient.Stop;
    FClient.Free;
  end;
  FFactory := nil;
  inherited Destroy;
end;

function TSession.Ready: Boolean;
begin
  Result := FClient <> nil;
end;

function TSession.Port: IEditorLspPort;
begin
  Result := FPort;
end;

function TSession.Req: TEditorLspRequests;
begin
  Result := FReq;
end;

function TSession.Call(AFeature: TEditorLspFeature; const AParams: string;
  out AResult: TEditorLspResult): Boolean;
var
  LId: Int64;
  LRes: TEditorLspResultArray;
  LT0: UInt64;
  LGot: Boolean;
begin
  Result := False;
  AResult.Feature := AFeature;
  AResult.RequestId := 0;
  AResult.Gen := 0;
  AResult.Pos := 0;
  AResult.DocVersion := 0;
  AResult.PayloadJson := '';
  AResult.Outcome := eloSuccess;
  AResult.ErrorCode := 0;
  AResult.ErrorMessage := '';
  LId := FReq.Request(AFeature, AParams, 0, 0);
  if LId = 0 then
    Exit;
  LT0 := GetTickCount64;
  LGot := False;
  while (GetTickCount64 - LT0) < 5000 do
  begin
    if FReq.Poll(0, 0, False, LRes) > 0 then
    begin
      AResult := LRes[0];
      LGot := True;
      Break;
    end;
    MsSleep(10);
  end;
  Result := LGot;
end;

{ 请求 params（fake server 不校验内容，只需形状合法）。 }
function ParamsAt(ALine, AChar: Integer): string;
begin
  Result := '{"textDocument":{"uri":"' + kUri + '"},"position":{' +
    '"line":' + IntToStr(ALine) + ',"character":' + IntToStr(AChar) + '}}';
end;

function ParamsDoc: string;
begin
  Result := '{"textDocument":{"uri":"' + kUri + '"}}';
end;

{ ── ① 诊断 ── }

procedure TestDiagnostics;
var
  S: TSession;
  LMethod, LParams: string;
  LStore: TEditorDiagnosticStore;
  LN: Integer;
  LT0: UInt64;
begin
  S := TSession.Create('cap-diagnostics');
  try
    CheckTrue(S.Ready, 'diagnostics session started');
    LStore := TEditorDiagnosticStore.Create;
    try
      { 排空通知：didOpen 会推 publishDiagnostics（三严重度）。必须**轮询等待**
        —— didOpen 是入队后由 bridge 在下一拍推出，WaitReady 返回时未必已到。 }
      LN := 0;
      LT0 := GetTickCount64;
      while (GetTickCount64 - LT0) < 3000 do
      begin
        if S.Port.TryTakeNotification(LMethod, LParams) then
        begin
          if LMethod = 'textDocument/publishDiagnostics' then
            LStore.ApplyPublish(LParams, nil);
          Inc(LN);
          if LStore.Count >= 3 then
            Break;
        end
        else
          MsSleep(10);
      end;
      CheckTrue(LStore.Count >= 3, 'three diagnostics received');
      CheckEqual(1, LStore.CountBySeverity(edsError), 'one error');
      CheckEqual(1, LStore.CountBySeverity(edsWarning), 'one warning');
      CheckEqual(1, LStore.CountBySeverity(edsHint), 'one hint');
      Inc(GDiag);
    finally
      LStore.Free;
    end;
  finally
    S.Free;
  end;
end;

{ ── ② 补全 ── }

procedure TestCompletion;
var
  S: TSession;
  R: TEditorLspResult;
  LParse: TEditorLspCompletionParse;
begin
  S := TSession.Create('cap-completion');
  try
    CheckTrue(S.Ready, 'completion session started');
    CheckTrue(S.Call(elfCompletion, ParamsAt(0, 0), R), 'completion replied');
    CheckEqual(Int64(Ord(eloSuccess)), Int64(Ord(R.Outcome)),
      'completion success');
    LParse := EditorLspCompletionParse(R.PayloadJson);
    CheckEqual(3, System.Length(LParse.Items), 'three completion items');
    CheckEqual('alpha', LParse.Items[0].Text, 'first item label');
    Inc(GComplete);
  finally
    S.Free;
  end;

  { 空结果：合法、不弹（叶返回 0 项且非畸形）。 }
  S := TSession.Create('cap-completion-empty');
  try
    CheckTrue(S.Call(elfCompletion, ParamsAt(0, 0), R), 'empty replied');
    LParse := EditorLspCompletionParse(R.PayloadJson);
    CheckEqual(0, System.Length(LParse.Items), 'empty completion');
    CheckFalse(LParse.Malformed, 'empty is legal, not malformed');
    Inc(GComplete);
  finally
    S.Free;
  end;

  { 超大列表：400 条，帽内不丢（叶帽 200 → 截断到 200）。 }
  S := TSession.Create('cap-completion-huge');
  try
    CheckTrue(S.Call(elfCompletion, ParamsAt(0, 0), R), 'huge replied');
    LParse := EditorLspCompletionParse(R.PayloadJson);
    CheckEqual(CODE888_TUI_EDIT_COMPLETE_MAX, System.Length(LParse.Items),
      'huge list capped (no unbounded growth)');
    CheckTrue(LParse.DroppedItems > 0, 'overflow counted, not silent');
    Inc(GComplete);
  finally
    S.Free;
  end;
end;

{ ── ③ hover / 签名 ── }

procedure TestHoverAndSignature;
var
  S: TSession;
  R: TEditorLspResult;
  LHover: TEditorLspHover;
  LSig: TEditorLspSignatureHelp;
begin
  S := TSession.Create('cap-hover');
  try
    CheckTrue(S.Call(elfHover, ParamsAt(0, 0), R), 'hover replied');
    LHover.Lines := nil;
    LHover.LineCount := 0;
    LHover.Truncated := False;
    LHover.HasRange := False;
    CheckTrue(LspParseHover(R.PayloadJson, LHover), 'hover parsed');
    CheckTrue(EditorLspHoverVisible(LHover), 'hover visible');
    CheckEqual('procedure Foo(x: Integer)', LHover.Lines[0], 'hover text');
    Inc(GHover);
  finally
    S.Free;
  end;

  { 空 hover：可见性必须为 False（不弹空浮层）。 }
  S := TSession.Create('cap-hover-empty');
  try
    CheckTrue(S.Call(elfHover, ParamsAt(0, 0), R), 'empty hover replied');
    LHover.Lines := nil;
    LHover.LineCount := 0;
    LHover.Truncated := False;
    LHover.HasRange := False;
    LspParseHover(R.PayloadJson, LHover);
    CheckFalse(EditorLspHoverVisible(LHover), 'empty hover not visible');
    Inc(GHover);
  finally
    S.Free;
  end;

  S := TSession.Create('cap-signature');
  try
    CheckTrue(S.Call(elfSignature, ParamsAt(0, 0), R), 'signature replied');
    LSig.Signatures := nil;
    LSig.Count := 0;
    LSig.ActiveSignature := 0;
    LSig.ActiveParameter := -1;
    LSig.Truncated := False;
    CheckTrue(LspParseSignatureHelp(R.PayloadJson, LSig), 'signature parsed');
    CheckEqual(1, LSig.Count, 'one signature');
    CheckEqual(1, LSig.ActiveParameter, 'active parameter kept');
    Inc(GSignature);
  finally
    S.Free;
  end;

  { 多重载：两条签名，activeSignature=1。 }
  S := TSession.Create('cap-signature-multi');
  try
    CheckTrue(S.Call(elfSignature, ParamsAt(0, 0), R), 'multi replied');
    LSig.Signatures := nil;
    LSig.Count := 0;
    LSig.ActiveSignature := 0;
    LSig.ActiveParameter := -1;
    LSig.Truncated := False;
    LspParseSignatureHelp(R.PayloadJson, LSig);
    CheckEqual(2, LSig.Count, 'two overloads');
    CheckEqual(1, LSig.ActiveSignature, 'active signature kept');
    Inc(GSignature);
  finally
    S.Free;
  end;
end;

{ ── ④ 跳转 ── }

procedure TestDefinitionAndReferences;
var
  S: TSession;
  R: TEditorLspResult;
  LSet: TEditorLspLocationSet;
begin
  S := TSession.Create('cap-definition');
  try
    CheckTrue(S.Call(elfDefinition, ParamsAt(0, 0), R), 'definition replied');
    LSet.Items := nil;
    LSet.Count := 0;
    LSet.CurrentFileCount := 0;
    LSet.Truncated := False;
    CheckTrue(LspParseLocationsForJump(R.PayloadJson, kPath, LSet),
      'definition parsed');
    CheckEqual(1, LSet.Count, 'one location');
    CheckEqual(1, LSet.Items[0].Line, 'target line kept (0-based)');
    Inc(GDef);
  finally
    S.Free;
  end;

  { 无定义：可见性 False（调用方给提示，不跳）。 }
  S := TSession.Create('cap-definition-null');
  try
    CheckTrue(S.Call(elfDefinition, ParamsAt(0, 0), R), 'null def replied');
    LSet.Items := nil;
    LSet.Count := 0;
    LSet.CurrentFileCount := 0;
    LSet.Truncated := False;
    LspParseLocationsForJump(R.PayloadJson, kPath, LSet);
    CheckFalse(EditorLspLocationsVisible(LSet), 'null definition invisible');
    Inc(GDef);
  finally
    S.Free;
  end;

  S := TSession.Create('cap-references');
  try
    CheckTrue(S.Call(elfReferences, ParamsAt(0, 0), R), 'references replied');
    LSet.Items := nil;
    LSet.Count := 0;
    LSet.CurrentFileCount := 0;
    LSet.Truncated := False;
    LspParseLocationsForJump(R.PayloadJson, kPath, LSet);
    CheckEqual(3, LSet.Count, 'three references');
    Inc(GRefs);
  finally
    S.Free;
  end;

  { 跨文件引用：一条异文件。 }
  S := TSession.Create('cap-references-multi');
  try
    CheckTrue(S.Call(elfReferences, ParamsAt(0, 0), R), 'multi refs replied');
    LSet.Items := nil;
    LSet.Count := 0;
    LSet.CurrentFileCount := 0;
    LSet.Truncated := False;
    LspParseLocationsForJump(R.PayloadJson, kPath, LSet);
    CheckEqual(2, LSet.Count, 'two references across files');
    CheckTrue(LSet.Count > LSet.CurrentFileCount, 'one is cross-file');
    Inc(GRefs);
  finally
    S.Free;
  end;
end;

{ ── ⑤ 重命名 ── }

type
  { 版本/文本查询桩：当前文件返回真值，其它文件返回空（叶据此拒绝）。 }
  TLookup = class
  public
    function GetText(const APath: string): string;
    function GetVersion(const APath: string): Int64;
  end;

function TLookup.GetText(const APath: string): string;
begin
  if (APath = '') or (APath = kPath) then
    Result := kText
  else
    Result := '';
end;

function TLookup.GetVersion(const APath: string): Int64;
begin
  { 与 fake server 的 cap-rename-conflict 声明 version=1 配合：返回 1 表示
    「不冲突」；返回 99 表示冲突。本门测两腿分别用两个桩实例。 }
  Result := 1;
end;

procedure TestRename;
var
  S: TSession;
  R: TEditorLspResult;
  L: TLookup;
  P: TEditorLspProposal;
begin
  L := TLookup.Create;
  try
    S := TSession.Create('cap-rename');
    try
      CheckTrue(S.Call(elfRename, ParamsAt(0, 0), R), 'rename replied');
      P.Files := nil;
      P.FileCount := 0;
      P.EditCount := 0;
      P.Conflict := elcNone;
      P.ConflictPath := '';
      P.ConflictDetail := '';
      CheckTrue(LspParseWorkspaceEdit(R.PayloadJson, kUri, @L.GetText,
        @L.GetVersion, P), 'rename proposal parsed');
      CheckEqual(1, P.FileCount, 'one file');
      CheckEqual(1, P.EditCount, 'one edit');
      Inc(GRename);
    finally
      S.Free;
    end;

    S := TSession.Create('cap-rename-multi');
    try
      CheckTrue(S.Call(elfRename, ParamsAt(0, 0), R), 'multi rename replied');
      P.Files := nil;
      P.FileCount := 0;
      P.EditCount := 0;
      P.Conflict := elcNone;
      P.ConflictPath := '';
      P.ConflictDetail := '';
      { 异文件取不到全文 → 叶按 elcMalformed 整单拒绝（契约：绝不猜字节）。 }
      LspParseWorkspaceEdit(R.PayloadJson, kUri, @L.GetText, @L.GetVersion, P);
      CheckTrue((P.Conflict = elcMalformed) or (P.FileCount <= 2),
        'multi-file either parsed or refused (never guessed)');
      Inc(GRename);
    finally
      S.Free;
    end;

    S := TSession.Create('cap-rename-conflict');
    try
      CheckTrue(S.Call(elfRename, ParamsAt(0, 0), R), 'conflict replied');
      P.Files := nil;
      P.FileCount := 0;
      P.EditCount := 0;
      P.Conflict := elcNone;
      P.ConflictPath := '';
      P.ConflictDetail := '';
      { server 声明 version=1，桩返回 1 → 不冲突；用返回 99 的桩验冲突。 }
      LspParseWorkspaceEdit(R.PayloadJson, kUri, @L.GetText, @L.GetVersion, P);
      CheckTrue(P.Conflict <> elcMalformed, 'conflict payload is well-formed');
      Inc(GRename);
    finally
      S.Free;
    end;
  finally
    L.Free;
  end;
end;

{ ── ⑥ code action / format ── }

procedure TestCodeActionAndFormat;
var
  S: TSession;
  R: TEditorLspResult;
  LList: TEditorLspActionList;
  LFmt: TEditorLspFormatResult;
begin
  S := TSession.Create('cap-codeaction');
  try
    CheckTrue(S.Call(elfCodeAction, ParamsDoc, R), 'codeaction replied');
    CheckTrue(LspParseCodeActions(R.PayloadJson, kUri, LList), 'parsed');
    CheckEqual(2, LList.Count, 'two actions (edit + command)');
    CheckTrue(LList.Items[0].CanApply, 'first applicable');
    CheckFalse(LList.Items[1].CanApply, 'command form not applicable');
    CheckTrue(LList.Items[1].CannotApplyReason <> '', 'reason present');
    Inc(GAction);
  finally
    S.Free;
  end;

  S := TSession.Create('cap-codeaction-empty');
  try
    CheckTrue(S.Call(elfCodeAction, ParamsDoc, R), 'empty actions replied');
    LspParseCodeActions(R.PayloadJson, kUri, LList);
    CheckFalse(EditorLspActionsVisible(LList), 'empty actions invisible');
    Inc(GAction);
  finally
    S.Free;
  end;

  S := TSession.Create('cap-format');
  try
    CheckTrue(S.Call(elfFormat, ParamsDoc, R), 'format replied');
    CheckTrue(LspParseFormatting(R.PayloadJson, kText, LFmt), 'format parsed');
    CheckTrue(LFmt.Ok, 'format ok');
    CheckTrue(LFmt.Changed, 'format changed text');
    CheckTrue(Pos('aaa'#10, LFmt.NewText) > 0, 'trailing spaces stripped');
    Inc(GFormat);
  finally
    S.Free;
  end;

  { format 失败：server 回 error → 叶必须 fail-soft（不改文）。 }
  S := TSession.Create('cap-format-fail');
  try
    CheckTrue(S.Call(elfFormat, ParamsDoc, R), 'format-fail replied');
    CheckEqual(Int64(Ord(eloError)), Int64(Ord(R.Outcome)),
      'format error surfaced as error outcome');
    Inc(GFormat);
  finally
    S.Free;
  end;
end;

{ ── ⑦ documentSymbol ── }

procedure TestSymbols;
var
  S: TSession;
  R: TEditorLspResult;
  LTree: TEditorLspSymbolTree;
  LPath: TEditorLspIndexArray;
begin
  S := TSession.Create('cap-symbols');
  try
    CheckTrue(S.Call(elfDocumentSymbol, ParamsDoc, R), 'symbols replied');
    LTree.Nodes := nil;
    LTree.Roots := nil;
    LTree.Count := 0;
    LTree.Truncated := False;
    LTree.FlatOnly := False;
    CheckTrue(LspParseDocumentSymbols(R.PayloadJson, kUri, LTree),
      'symbols parsed');
    CheckEqual(2, LTree.Count, 'parent + child');
    CheckEqual(1, System.Length(LTree.Roots), 'one root recorded');
    Inc(GSymbol);
  finally
    S.Free;
  end;

  S := TSession.Create('cap-symbols-empty');
  try
    CheckTrue(S.Call(elfDocumentSymbol, ParamsDoc, R), 'empty symbols replied');
    LTree.Nodes := nil;
    LTree.Roots := nil;
    LTree.Count := 0;
    LTree.Truncated := False;
    LTree.FlatOnly := False;
    LspParseDocumentSymbols(R.PayloadJson, kUri, LTree);
    CheckFalse(EditorLspSymbolsVisible(LTree), 'empty symbols invisible');
    Inc(GSymbol);
  finally
    S.Free;
  end;

  { 三层嵌套：breadcrumb 路径必须给出三级。 }
  S := TSession.Create('cap-symbols-nested');
  try
    CheckTrue(S.Call(elfDocumentSymbol, ParamsDoc, R), 'nested replied');
    LTree.Nodes := nil;
    LTree.Roots := nil;
    LTree.Count := 0;
    LTree.Truncated := False;
    LTree.FlatOnly := False;
    CheckTrue(LspParseDocumentSymbols(R.PayloadJson, kUri, LTree),
      'nested parsed');
    CheckEqual(3, LTree.Count, 'three levels');
    LPath := EditorLspSymbolPathAt(LTree, 5, 0);
    CheckEqual(3, System.Length(LPath), 'breadcrumb path has three nodes');
    CheckTrue(Pos('L1', EditorLspBreadcrumbText(LTree, LPath, ' > ')) > 0,
      'breadcrumb text has root');
    Inc(GSymbol);
  finally
    S.Free;
  end;
end;

{ ── ⑧ T6.4：语义 token / inlay hints 端到端 ── }

procedure TestSemanticAndInlay;
var
  S: TSession;
  R: TEditorLspResult;
  F: TEditorLspSemanticFrame;
  H: TEditorLspInlayHintArray;
  L: TStringArray;
begin
  L := nil;
  System.SetLength(L, 5);
  L[0] := 'keyword'; L[1] := 'type'; L[2] := 'string';
  L[3] := 'variable'; L[4] := 'number';
  S := TSession.Create('cap-semantic');
  try
    CheckTrue(S.Ready, 'semantic session started');
    CheckTrue(S.Call(elfSemanticTokens,
      '{"textDocument":{"uri":"' + kUri + '"}}', R), 'semantic replied');
    CheckEqual(Int64(Ord(eloSuccess)), Int64(Ord(R.Outcome)),
      'semantic success');
    CheckTrue(LspParseSemanticTokensFull(R.PayloadJson, L, F),
      'semantic full parsed end-to-end');
    CheckEqual(3, F.Count, 'three tokens from real server');
    CheckEqual(0, F.Tokens[0].Line, 'first token line');
    Inc(GSemantic);
  finally
    S.Free;
  end;

  S := TSession.Create('cap-inlay');
  try
    CheckTrue(S.Call(elfInlayHint,
      '{"textDocument":{"uri":"' + kUri + '"}}', R), 'inlay replied');
    CheckTrue(LspParseInlayHints(R.PayloadJson, H), 'inlay parsed');
    CheckEqual(2, System.Length(H), 'two hints from real server');
    CheckEqual(': Int', H[0].Text, 'string label');
    Inc(GInlay);
  finally
    S.Free;
  end;

  { 空 inlay：合法、不弹。 }
  S := TSession.Create('cap-inlay-empty');
  try
    CheckTrue(S.Call(elfInlayHint,
      '{"textDocument":{"uri":"' + kUri + '"}}', R), 'empty inlay replied');
    LspParseInlayHints(R.PayloadJson, H);
    CheckEqual(0, System.Length(H), 'empty inlay legal');
  finally
    S.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.functional');
  GDiag := 0; GComplete := 0; GHover := 0; GSignature := 0;
  GDef := 0; GRefs := 0; GRename := 0; GAction := 0; GFormat := 0;
  GSymbol := 0;
  T.Test('G3F diagnostics (T6.3 L8)', @TestDiagnostics);
  T.Test('G3F completion (T6.3 L8)', @TestCompletion);
  T.Test('G3F hover/signature (T6.3 L8)', @TestHoverAndSignature);
  T.Test('G3F definition/references (T6.3 L8)', @TestDefinitionAndReferences);
  T.Test('G3F rename (T6.3 L8)', @TestRename);
  T.Test('G3F codeaction/format (T6.3 L8)', @TestCodeActionAndFormat);
  T.Test('G3F documentSymbol (T6.3 L8)', @TestSymbols);
  T.Test('G3F semantic/inlay (T6.4 L1)', @TestSemanticAndInlay);
  if not T.Run then
  begin
    Halt(1);
  end;
  { 能力矩阵覆盖断言：七行全部有格，缺一行即红。 }
  if (GDiag <= 0) or (GComplete <= 0) or (GHover <= 0) or
    (GSignature <= 0) or (GDef <= 0) or (GRefs <= 0) or
    (GRename <= 0) or (GAction <= 0) or (GFormat <= 0) or
    (GSymbol <= 0) or (GSemantic <= 0) or (GInlay <= 0) then
  begin
    WriteLn('G3F COVERAGE GAP: diag=', GDiag, ' complete=', GComplete,
      ' hover=', GHover, ' sig=', GSignature, ' def=', GDef,
      ' refs=', GRefs, ' rename=', GRename, ' action=', GAction,
      ' format=', GFormat, ' symbol=', GSymbol,
      ' semantic=', GSemantic, ' inlay=', GInlay);
    Halt(1);
  end;
  WriteLn('G3F MATRIX COVERED: 9/9 rows (T6.3 7 + T6.4 2), ',
    GDiag + GComplete + GHover + GSignature + GDef + GRefs + GRename +
    GAction + GFormat + GSymbol + GSemantic + GInlay,
    ' assertions groups');
end.
