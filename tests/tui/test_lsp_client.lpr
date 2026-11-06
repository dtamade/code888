program test_lsp_client;

{**
 * T6.0 — 编辑器 LSP 窄口契约骨架。
 * T6.1 L1 — stdio transport 门测（spawn/pipe/超时读/stderr 环）。
 *
 * 纯契约覆盖（§6.3）：变更记录、能力名/集合文本、
 * `IEditorLspPort` 的引用语义与 `TEditorLspNullPort` 的零开销兜底。
 * 传输层用确定性假 server（tests/tui/lsp/fake_server.py）走真进程/真管道：
 * ok 握手、timeout 读超时、crash stderr 归因、huge 帧帽、stderr 环纯函数。
 * 真正的 client 线程/队列/超时/取消/重启门测在 T6.1 L2 扩展。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.platform.env,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tools.lsp.codec,
  code888.lsp.transport,
  code888.tui.editor.lsp;

procedure TestChangeMake;
var
  C: TEditorLspChange;
begin
  C := EditorLspChangeMake(12, 3, 'abc');
  CheckEqual(Int64(12), C.StartByte, 'change start byte');
  CheckEqual(Int64(3), C.OldLen, 'change old len');
  CheckEqual('abc', C.NewText, 'change new text');
  C := EditorLspChangeMake(0, 0, '');
  CheckEqual(Int64(0), C.StartByte, 'empty change start');
  CheckEqual('', C.NewText, 'empty change text');
end;

procedure TestCapabilityNames;
var
  C: TEditorLspCapability;
  LSeen: Integer;
begin
  LSeen := 0;
  for C := Low(TEditorLspCapability) to High(TEditorLspCapability) do
  begin
    CheckTrue(EditorLspCapabilityName(C) <> '', 'capability name non-empty');
    CheckTrue(EditorLspCapabilityName(C) <> 'unknown',
      'capability name known');
    Inc(LSeen);
  end;
  CheckEqual(Int64(11), Int64(LSeen), 'eleven capabilities (section 6.3)');
  CheckEqual('diagnostics', EditorLspCapabilityName(elcDiagnostics),
    'diagnostics name');
  CheckEqual('codeAction', EditorLspCapabilityName(elcCodeAction),
    'codeAction name');
end;

procedure TestCapabilitySetText;
var
  S: TEditorLspCapabilities;
begin
  S := [];
  CheckEqual('', EditorLspCapabilitySetToText(S), 'empty set text');
  S := [elcHover];
  CheckEqual('hover', EditorLspCapabilitySetToText(S), 'single capability');
  { 集合文本按枚举序（稳定，便于日志/门测），不是插入序。 }
  S := [elcDiagnostics, elcCompletion, elcDefinition];
  CheckEqual('completion|definition|diagnostics',
    EditorLspCapabilitySetToText(S), 'capability set enum order');
end;

procedure TestNullPort;
var
  P: IEditorLspPort;
  LId: Int64;
  LPayload, LMethod: string;
begin
  P := TEditorLspNullPort.Create;
  { 写方法必须零异常、零副作用（LSP 未启用时的默认实现）。 }
  P.DidOpen('a.pas', 'abc', 'pascal');
  P.DidChange('a.pas', 1, EditorLspChangeMake(1, 1, 'x'));
  P.DidSave('a.pas');
  P.DidClose('a.pas');
  CheckEqual(Int64(0), P.Request('textDocument/hover', '{}'),
    'null request id is zero');
  P.Cancel(99);

  { 轮询恒 False，且出参被清空（不把调用方栈上的旧值当数据）。 }
  LId := 42;
  LPayload := 'sentinel';
  CheckFalse(P.TryTakeResponse(LId, LPayload), 'null has no response');
  CheckEqual(Int64(0), LId, 'null response id cleared');
  CheckEqual('', LPayload, 'null response payload cleared');
  LMethod := 'sentinel';
  LPayload := 'sentinel2';
  CheckFalse(P.TryTakeNotification(LMethod, LPayload),
    'null has no notification');
  CheckEqual('', LMethod, 'null notification method cleared');
  CheckEqual('', LPayload, 'null notification payload cleared');
  CheckTrue(P.Capabilities = [], 'null capabilities empty');
  P := nil;
end;

procedure TestNullPortIsInterface;
var
  P: IEditorLspPort;
begin
  { 接口赋值/释放（引用计数）不得泄漏或异常；空端口可安全替换为 nil。 }
  P := TEditorLspNullPort.Create;
  CheckTrue(P <> nil, 'null port assigned to interface');
  P.DidSave('x');
  P := nil;
  CheckTrue(P = nil, 'null port released');
end;

function PythonExe: string;
begin
  Result := GetEnv('CODE888_PYTHON');
  if Result = '' then
    Result := 'python3';
end;

{ 假 server 定位：优先仓库根相对路径（make 从根运行）；否则按可执行
  文件 build/bin/../.. 回退，脚本自身用 __file__ 找同目录。 }
function LspFakeServerPath: string;
var
  LExe, LDir: string;
  LI: Integer;
begin
  if FileExists('tests/tui/lsp/fake_server.py') then
    Exit('tests/tui/lsp/fake_server.py');
  LExe := ParamStr(0);
  LI := System.Length(LExe);
  while (LI > 0) and (LExe[LI] <> '/') do
    Dec(LI);
  if LI = 0 then
    Exit('tests/tui/lsp/fake_server.py');
  LDir := Copy(LExe, 1, LI - 1);
  Result := LDir + '/../../tests/tui/lsp/fake_server.py';
end;

procedure TestTransportHandshake;
var
  Tr: TLspStdioTransport;
  LErr, LBody, LResult: string;
  LCode: Integer;
  LOutcome: TLspReadOutcome;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'ok']);
  try
    CheckTrue(Tr.Start(LErr), 'transport starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize',
      '{"processId":null,"rootUri":null,"capabilities":{}}'), LErr),
      'initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LOutcome)),
      'initialize frame: ' + LErr);
    CheckTrue(LspParseResponse(LBody, 1, LResult, LErr),
      'initialize response parses: ' + LErr);
    CheckTrue(Pos('hoverProvider', LResult) > 0,
      'initialize result carries capabilities');
    CheckTrue(Tr.SendFrame(LspBuildRequest(2, 'shutdown', 'null'), LErr),
      'shutdown sent: ' + LErr);
    LOutcome := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LOutcome)),
      'shutdown frame: ' + LErr);
    CheckTrue(LspParseResponse(LBody, 2, LResult, LErr),
      'shutdown response parses: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildNotify('exit', 'null'), LErr),
      'exit sent: ' + LErr);
    CheckTrue(Tr.WaitExit(3000, LCode), 'server exits after exit notification');
    CheckEqual(0, LCode, 'clean exit code');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportReadTimeout;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'timeout']);
  try
    CheckTrue(Tr.Start(LErr), 'timeout server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'timeout initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(300, LBody, LErr);
    CheckEqual(Int64(Ord(lroTimeout)), Int64(Ord(LOutcome)),
      'silent server returns lroTimeout');
    CheckEqual('', LBody, 'timeout leaves body empty');
    CheckTrue(Tr.IsRunning, 'server still alive after read timeout');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportCrashStderr;
var
  Tr: TLspStdioTransport;
  LErr: string;
  LCode: Integer;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'crash']);
  try
    CheckTrue(Tr.Start(LErr), 'crash server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'crash initialize sent: ' + LErr);
    CheckTrue(Tr.WaitExit(3000, LCode), 'crash server exits');
    CheckEqual(3, LCode, 'crash exit code');
    Tr.PollStderr;
    CheckTrue(Pos('boom', Tr.StderrText) > 0,
      'stderr captured: [' + Tr.StderrText + ']');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportFrameCap;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'huge']);
  try
    Tr.FrameCapBytes := 1024 * 1024;    { huge 模式回 2MiB，本测试故意压低帽 }
    CheckTrue(Tr.Start(LErr), 'huge server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'huge initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroError)), Int64(Ord(LOutcome)),
      'frame cap rejects oversized frame');
    CheckTrue(Pos('frame too large', LErr) > 0,
      'frame cap reason: ' + LErr);
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestStderrRingPure;
var
  R: TLspStderrRing;
begin
  R.Data := '';
  R.Dropped := 0;
  CheckTrue(LspStderrRingAppend(R, 'abcd', 6), 'ring accepts first chunk');
  CheckEqual('abcd', LspStderrRingText(R), 'ring keeps first chunk');
  CheckEqual(Int64(0), R.Dropped, 'nothing dropped yet');
  CheckTrue(LspStderrRingAppend(R, 'efgh', 6), 'ring accepts overflow chunk');
  CheckEqual('cdefgh', LspStderrRingText(R), 'ring keeps tail');
  CheckEqual(Int64(2), R.Dropped, 'overflow counted');
  R.Data := '';
  R.Dropped := 0;
  CheckTrue(LspStderrRingAppend(R, '0123456789', 4), 'ring accepts big chunk');
  CheckEqual('6789', LspStderrRingText(R), 'big chunk tail only');
  CheckEqual(Int64(6), R.Dropped, 'big chunk dropped prefix');
  CheckTrue(LspStderrRingAppend(R, '', 4), 'empty chunk is a no-op');
  CheckEqual('6789', LspStderrRingText(R), 'empty chunk keeps data');
  CheckFalse(LspStderrRingAppend(R, 'x', 0), 'zero cap rejected');

  { 裁剪点落在 UTF-8 续字节时前移到 lead byte（不为半个码位开天窗）。 }
  R.Data := '';
  R.Dropped := 0;
  CheckTrue(LspStderrRingAppend(R, 'abcdef' + #$E4#$B8#$AD + 'xy', 5),
    'ring accepts UTF-8 overflow');
  CheckEqual(#$E4#$B8#$AD + 'xy', LspStderrRingText(R),
    'ring UTF-8 aligned tail');
  CheckEqual(Int64(6), R.Dropped, 'ring UTF-8 aligned drop');
  R.Data := '';
  R.Dropped := 0;
  CheckTrue(LspStderrRingAppend(R, 'abcdef' + #$E4#$B8#$AD + 'xy', 3),
    'ring accepts deep UTF-8 overflow');
  CheckEqual('xy', LspStderrRingText(R), 'ring skips whole split char');
  CheckEqual(Int64(9), R.Dropped, 'ring deep alignment drop');
end;

procedure TestTransportBadJson;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'bad-json']);
  try
    CheckTrue(Tr.Start(LErr), 'bad-json server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'bad-json initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LOutcome)),
      'bad-json raw frame delivered');
    CheckTrue(Pos('not json', LBody) > 0, 'bad-json body untouched');
    CheckEqual('', LErr, 'transport does not validate JSON');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportSlow;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
  LElapsed: UInt64;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'slow', '--delay-ms', '250']);
  try
    CheckTrue(Tr.Start(LErr), 'slow server starts: ' + LErr);
    LElapsed := GetTickCount64;
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'slow initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(5000, LBody, LErr);
    LElapsed := GetTickCount64 - LElapsed;
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LOutcome)),
      'slow frame eventually arrives');
    CheckTrue(Pos('"id"', LBody) > 0, 'slow response body');
    CheckTrue(LElapsed >= 180, 'slow honored delay (ms=' +
      IntToStr(LElapsed) + ')');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportHugeOk;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'huge']);
  try
    CheckTrue(Tr.Start(LErr), 'huge server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'huge initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(8000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LOutcome)),
      'huge frame under cap delivered: ' + LErr);
    CheckTrue(System.Length(LBody) > 1024 * 1024, 'huge body > 1 MiB');
    CheckTrue(Pos('hoverProvider', LBody) > 0, 'huge body is valid JSON');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportZeroBudgetPoll;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
  LStart: UInt64;
  LFound: Boolean;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'ok']);
  try
    CheckTrue(Tr.Start(LErr), 'poll server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'poll initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LOutcome)),
      'poll handshake frame');
    { 数据已在管道里时，0 预算也必须先 poll 一次（否则永远误报超时）。 }
    CheckTrue(Tr.SendFrame(LspBuildRequest(2, 'textDocument/hover',
      '{"textDocument":{"uri":"file:///t.txt"},"position":{"line":0,' +
      '"character":0}}'), LErr), 'hover sent: ' + LErr);
    MsSleep(150);
    LFound := False;
    LStart := GetTickCount64;
    repeat
      LOutcome := Tr.ReadFrame(0, LBody, LErr);
      if LOutcome = lroFrame then
      begin
        LFound := True;
        Break;
      end;
      if LOutcome <> lroTimeout then
        Break;
      MsSleep(10);
    until GetTickCount64 - LStart >= 3000;
    CheckTrue(LFound, 'zero-budget poll consumes available frame');
  finally
    Tr.Stop;
    Tr.Free;
  end;
end;

procedure TestTransportStopBounded;
var
  Tr: TLspStdioTransport;
  LErr: string;
  LElapsed: UInt64;
begin
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'timeout']);
  try
    CheckTrue(Tr.Start(LErr), 'stop-bounded server starts: ' + LErr);
    LElapsed := GetTickCount64;
    Tr.Stop;
    LElapsed := GetTickCount64 - LElapsed;
    CheckTrue(LElapsed < 1000, 'Stop bounded (ms=' +
      IntToStr(LElapsed) + ')');
    CheckFalse(Tr.IsRunning, 'stopped server not running');
    Tr.Stop;
    CheckFalse(Tr.IsRunning, 'repeated Stop safe');
  finally
    Tr.Free;
  end;
end;

procedure TestTransportFailSoft;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
begin
  Tr := TLspStdioTransport.Create('code888-no-such-lsp-server-xyz', []);
  try
    CheckFalse(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'not started: send fails');
    CheckTrue(Pos('not started', LErr) > 0, 'not started: explicit error');
    CheckEqual(Int64(Ord(lroError)),
      Int64(Ord(Tr.ReadFrame(0, LBody, LErr))),
      'not started: read fails');
    CheckFalse(Tr.IsRunning, 'not started: not running');
    Tr.Stop;
    CheckFalse(Tr.Start(LErr), 'missing server: start fails');
    CheckTrue(Pos('spawn failed', LErr) > 0,
      'missing server: spawn error: ' + LErr);
    CheckFalse(Tr.IsRunning, 'missing server: not running');
  finally
    Tr.Free;
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui-editor-lsp-port');
  T.Test('change make (T6.0)', @TestChangeMake);
  T.Test('capability names (T6.0)', @TestCapabilityNames);
  T.Test('capability set text (T6.0)', @TestCapabilitySetText);
  T.Test('null port (T6.0)', @TestNullPort);
  T.Test('null port interface (T6.0)', @TestNullPortIsInterface);
  T.Test('lsp transport handshake (T6.1)', @TestTransportHandshake);
  T.Test('lsp transport read timeout (T6.1)', @TestTransportReadTimeout);
  T.Test('lsp transport crash stderr (T6.1)', @TestTransportCrashStderr);
  T.Test('lsp transport frame cap (T6.1)', @TestTransportFrameCap);
  T.Test('lsp stderr ring pure (T6.1)', @TestStderrRingPure);
  T.Test('lsp transport bad-json (T6.1)', @TestTransportBadJson);
  T.Test('lsp transport slow (T6.1)', @TestTransportSlow);
  T.Test('lsp transport huge under cap (T6.1)', @TestTransportHugeOk);
  T.Test('lsp transport zero-budget poll (T6.1)', @TestTransportZeroBudgetPoll);
  T.Test('lsp transport stop bounded (T6.1)', @TestTransportStopBounded);
  T.Test('lsp transport fail-soft (T6.1)', @TestTransportFailSoft);
  if not T.Run then
    Halt(1);
end.
