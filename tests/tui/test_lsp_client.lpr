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
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.platform.env,
  nextpas.core.sync,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tools.lsp.codec,
  code888.lsp.transport,
  code888.lsp.client,
  code888.tui.editor.lsp,
  code888.tui.lsp.bridge;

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

{ M2（2026-11-26 全仓审查）：**LSP stdin 写无超时，Stop 打不断**。
  根因：`TLspStdioTransport.Stop` 里只做 `FStdin := nil`（置空接口引用），
  **不关闭管道**；worker 若正阻塞在 `FStdin.Write`（服务端停止读 stdin、
  管道 64KiB 写满），这次写永远不返回 ⇒ Stop 停不下 worker ⇒
  `JoinWorker` 在 5s 超时后回落**无界 `WaitFor`** ⇒ UI 线程永久挂死。
  本门：服务端 answer 首帧后不再读 stdin（`stuck` 模式），客户端灌大帧把管道
  写满，断言 `Stop` 能在有界时间内返回。 }
var
  GBigFrame: string = '';
  GTr: TLspStdioTransport = nil;
  GWriteDone: IEvent = nil;

function BlockedWriteTask(AParam: Pointer): PtrInt;
var
  LE: string;
begin
  Result := 0;
  try
    GTr.SendFrame(GBigFrame, LE);   { 预期在此阻塞，直到 Stop 关写端 }
  except
  end;
  if GWriteDone <> nil then
    GWriteDone.SetEvent;
end;

procedure TestTransportStopInterruptsBlockedWrite;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LOutcome: TLspReadOutcome;
  T0: QWord;
  ElapsedMs: QWord;
  Big: string;
  I: Integer;
  LJoined: Boolean;
  GWriteTid: TThreadID;
  UNUSED: Integer;
begin
  LJoined := False;
  GWriteTid := TThreadID(0);
  UNUSED := 0;
  GWriteDone := Event(False);
  Tr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'stuck']);
  try
    CheckTrue(Tr.Start(LErr), 'stuck server starts: ' + LErr);
    CheckTrue(Tr.SendFrame(LspBuildRequest(1, 'initialize', '{}'), LErr),
      'initialize sent: ' + LErr);
    LOutcome := Tr.ReadFrame(3000, LBody, LErr);
    CheckTrue(LOutcome = lroFrame, 'initialize answered');
    { 灌 8MiB 大帧：管道必然写满，worker 阻塞在 Write。 }
    Big := '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{'
      + '"text":"' + StringOfChar('x', 8 * 1024 * 1024) + '"}}';
    { 关键：SendFrame 是**同步阻塞**的，必须在独立线程里写——在主线程写会
      让本门自己卡住、永远走不到 Stop（初版就踩了这个坑，表现为 RC=124）。
      这里扔到线程池，主线程继续走 Stop。 }
    GBigFrame := Big;
    GTr := Tr;
    CheckTrue(BeginThread(@BlockedWriteTask, nil, GWriteTid) <> TThreadID(0),
      'M2: blocked writer thread started');
    { 给写线程一点时间真正卡在管道写里。 }
    for I := 1 to 25 do
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    T0 := GetTickCount64;
    Tr.Stop;
    ElapsedMs := GetTickCount64 - T0;
    CheckTrue(ElapsedMs < 5000,
      'M2: Stop must interrupt a blocked stdin write (took ' +
      IntToStr(ElapsedMs) + ' ms)');
    { 写线程也必须真正退出（否则等于泄漏一个挂死线程）。 }
    LJoined := GWriteDone.WaitTimeout(TDuration.FromSeconds(5));
    CheckTrue(LJoined, 'M2: blocked writer must unblock after Stop');

    { JoinWorker 有界性：再调一次 Stop（内部走 JoinWorker）必须及时返回。
      **诚实边界（实测得出）**：本门不能单独证明 JoinWorker 的修复承重——
      因为 Stop 里 KillTree 会让子进程死亡、写自然失败，worker 通常在 5s 内
      就退出了。真正能红的是「Close + KillTree 同时撤掉」的完全回退（见
      progress 记录的负控：那种情况下本门在 5.75s 报
      `blocked writer must unblock after Stop`）。故本断言定位为**回归保护**，
      而非 JoinWorker 分支的独立证明。 }
    T0 := GetTickCount64;
    Tr.Stop;
    ElapsedMs := GetTickCount64 - T0;
    CheckTrue(ElapsedMs < 8000,
      'M2: Stop must return promptly (took ' + IntToStr(ElapsedMs) + ' ms)');
  finally
    GWriteDone := nil;
    GTr := nil;
    GBigFrame := '';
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

procedure TestTransportBadHeader;
var
  LBuf, LBody, LErr: string;
  LTr: TLspStdioTransport;
  LOutcome: TLspReadOutcome;
  LStart: UInt64;
begin
  { 纯层：畸形头必须返回 bad-header，而不是 need-more。 }
  LBuf := 'Content-Length: nope' + #13#10#13#10 + '{}';
  CheckEqual(Int64(Ord(lfdBadHeader)),
    Int64(Ord(LspFrameDecodeEx(LBuf, LBody))), 'bad length header');
  CheckEqual('', LBody, 'bad header yields no body');

  LBuf := 'X: y' + #13#10#13#10 + '{}';
  CheckEqual(Int64(Ord(lfdBadHeader)),
    Int64(Ord(LspFrameDecodeEx(LBuf, LBody))), 'missing content-length');

  LBuf := 'Content-Length: 2' + #13#10 + 'Content-Length: 2' +
    #13#10#13#10 + '{}';
  CheckEqual(Int64(Ord(lfdBadHeader)),
    Int64(Ord(LspFrameDecodeEx(LBuf, LBody))), 'duplicate content-length');

  LBuf := 'Content-Length: 2x' + #13#10#13#10 + '{}';
  CheckEqual(Int64(Ord(lfdBadHeader)),
    Int64(Ord(LspFrameDecodeEx(LBuf, LBody))), 'junk after length');

  LBuf := 'Content-Length: 5' + #13#10#13#10 + '{"a"';
  CheckEqual(Int64(Ord(lfdNeedMore)),
    Int64(Ord(LspFrameDecodeEx(LBuf, LBody))), 'incomplete body needs more');
  LBuf := LBuf + '}';
  CheckEqual(Int64(Ord(lfdFrame)),
    Int64(Ord(LspFrameDecodeEx(LBuf, LBody))), 'split frame completes');
  CheckEqual('{"a"}', LBody, 'split frame body');

  { 进程层：bad-header 服务器保持连接，transport 必须立即报错而非等 EOF。 }
  LTr := TLspStdioTransport.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'bad-header']);
  try
    CheckTrue(LTr.Start(LErr), 'bad-header server starts: ' + LErr);
    LStart := GetTickCount64;
    LOutcome := LTr.ReadFrame(1000, LBody, LErr);
    CheckEqual(Int64(Ord(lroError)), Int64(Ord(LOutcome)),
      'bad-header fails fast: ' + LErr);
    CheckTrue(Pos('bad frame header', LErr) > 0,
      'bad-header explicit error: ' + LErr);
    CheckTrue(GetTickCount64 - LStart < 500, 'bad-header within 500ms');
  finally
    LTr.Stop;
    LTr.Free;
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

{ ── T6.1 L2：脚本化假 transport（不起进程） ── }

type
  TFakeTransport = class(TLspTransportBase)
  private
    FLock: INativeMutex;
    FInbox: array of string;
    FInboxHead: Integer;
    FSent: array of string;
    FStopped: Boolean;
    FAutoRespond: Boolean;
    FAutoHover: Boolean;
    FExitAfterInitialize: Boolean;
    function SentCount: Integer;
    function SentAt(AIndex: Integer): string;
    function PendingInbox: Integer;
    procedure EnqueueResult(AId: Int64; const AResultJson: string);
  public
    constructor Create;
    destructor Destroy; override;
    function Start(out AErr: string): Boolean; override;
    procedure Stop; override;
    function IsRunning: Boolean; override;
    function TryWait(out AExitCode: Integer): Boolean; override;
    function SendFrame(const AFrame: string; out AErr: string): Boolean; override;
    function ReadFrame(ATimeoutMs: Int32; out ABody, AErr: string): TLspReadOutcome; override;
    procedure PollStderr; override;
    function StderrText: string; override;
    function StderrDroppedBytes: Int64; override;
    procedure EnqueueBody(const ABody: string);
    function HasSentMethod(const AMethod: string): Boolean;
    function HasSentText(const AText: string): Boolean;
    property AutoRespond: Boolean read FAutoRespond write FAutoRespond;
    property AutoHover: Boolean read FAutoHover write FAutoHover;
    property ExitAfterInitialize: Boolean read FExitAfterInitialize
      write FExitAfterInitialize;
  end;

  TFakeFactory = class(TInterfacedObject, ILspTransportFactory)
  private
    FTransports: array of TFakeTransport;
    FCreated: Integer;
  public
    procedure Add(ATransport: TFakeTransport);
    function CreateTransport(out AErr: string): TLspTransportBase;
    property Created: Integer read FCreated;
  end;

constructor TFakeTransport.Create;
begin
  inherited Create;
  FLock := Mutex;
  FInbox := nil;
  FInboxHead := 0;
  FSent := nil;
  FStopped := False;
  FAutoRespond := True;
  FAutoHover := False;
  FExitAfterInitialize := False;
end;

destructor TFakeTransport.Destroy;
begin
  FLock := nil;
  inherited Destroy;
end;

function TFakeTransport.Start(out AErr: string): Boolean;
begin
  AErr := '';
  Result := True;
end;

procedure TFakeTransport.Stop;
begin
  FLock.Acquire;
  try
    FStopped := True;
  finally
    FLock.Release;
  end;
end;

function TFakeTransport.IsRunning: Boolean;
begin
  FLock.Acquire;
  try
    Result := not FStopped;
  finally
    FLock.Release;
  end;
end;

function TFakeTransport.TryWait(out AExitCode: Integer): Boolean;
begin
  FLock.Acquire;
  try
    Result := FStopped;
    AExitCode := 0;
  finally
    FLock.Release;
  end;
end;

procedure TFakeTransport.EnqueueResult(AId: Int64;
  const AResultJson: string);
begin
  EnqueueBody('{"jsonrpc":"2.0","id":' + IntToStr(AId) + ',"result":' +
    AResultJson + '}');
end;

procedure TFakeTransport.EnqueueBody(const ABody: string);
begin
  FLock.Acquire;
  try
    SetLength(FInbox, System.Length(FInbox) + 1);
    FInbox[High(FInbox)] := ABody;
  finally
    FLock.Release;
  end;
end;

function TFakeTransport.SentCount: Integer;
begin
  FLock.Acquire;
  try
    Result := System.Length(FSent);
  finally
    FLock.Release;
  end;
end;

function TFakeTransport.SentAt(AIndex: Integer): string;
begin
  FLock.Acquire;
  try
    if (AIndex >= 0) and (AIndex < System.Length(FSent)) then
      Result := FSent[AIndex]
    else
      Result := '';
  finally
    FLock.Release;
  end;
end;

function TFakeTransport.PendingInbox: Integer;
begin
  FLock.Acquire;
  try
    Result := System.Length(FInbox) - FInboxHead;
  finally
    FLock.Release;
  end;
end;

function TFakeTransport.SendFrame(const AFrame: string;
  out AErr: string): Boolean;
var
  LBuffer, LBody: string;
  LKind: TLspEnvelopeKind;
  LId: Int64;
  LMethod, LParams, LResult, LError: string;
begin
  Result := False;
  AErr := '';
  LBuffer := AFrame;
  if not LspFrameDecode(LBuffer, LBody) then
  begin
    AErr := 'fake: bad frame';
    Exit;
  end;
  LspParseEnvelope(LBody, LKind, LId, LMethod, LParams, LResult, LError);
  FLock.Acquire;
  try
    SetLength(FSent, System.Length(FSent) + 1);
    FSent[High(FSent)] := AFrame;
  finally
    FLock.Release;
  end;
  if LMethod = 'initialize' then
  begin
    if FAutoRespond then
      EnqueueResult(1, '{"capabilities":{"hoverProvider":true,' +
        '"completionProvider":{"triggerCharacters":["."]}}}');
    if FExitAfterInitialize then
      Stop;
  end
  else if LMethod = 'shutdown' then
    EnqueueResult(LId, 'null')
  else if LMethod = 'textDocument/hover' then
  begin
    if FAutoHover then
      EnqueueResult(LId,
        '{"contents":{"kind":"plaintext","value":"fake hover"}}');
  end
  else if LMethod = 'exit' then
    Stop
  else if LKind = lekRequest then
    EnqueueResult(LId, 'null');
  Result := True;
end;

function TFakeTransport.ReadFrame(ATimeoutMs: Int32; out ABody: string;
  out AErr: string): TLspReadOutcome;
begin
  ABody := '';
  AErr := '';
  FLock.Acquire;
  try
    if FInboxHead < System.Length(FInbox) then
    begin
      ABody := FInbox[FInboxHead];
      Inc(FInboxHead);
      if FInboxHead = System.Length(FInbox) then
      begin
        FInbox := nil;
        FInboxHead := 0;
      end;
      Exit(lroFrame);
    end;
  finally
    FLock.Release;
  end;
  if ATimeoutMs > 0 then
    MsSleep(ATimeoutMs);
  Result := lroTimeout;
end;

procedure TFakeTransport.PollStderr;
begin
end;

function TFakeTransport.StderrText: string;
begin
  Result := '';
end;

function TFakeTransport.StderrDroppedBytes: Int64;
begin
  Result := 0;
end;

function TFakeTransport.HasSentMethod(const AMethod: string): Boolean;
var
  LI: Integer;
  LBuffer, LBody: string;
  LKind: TLspEnvelopeKind;
  LId: Int64;
  LFoundMethod, LParams, LResult, LError: string;
begin
  Result := False;
  for LI := 0 to SentCount - 1 do
  begin
    LBuffer := SentAt(LI);
    if not LspFrameDecode(LBuffer, LBody) then
      Continue;
    LspParseEnvelope(LBody, LKind, LId, LFoundMethod, LParams, LResult, LError);
    if LFoundMethod = AMethod then
      Exit(True);
  end;
end;

function TFakeTransport.HasSentText(const AText: string): Boolean;
var
  LI: Integer;
begin
  Result := False;
  for LI := 0 to SentCount - 1 do
    if Pos(AText, SentAt(LI)) > 0 then
      Exit(True);
end;

procedure TFakeFactory.Add(ATransport: TFakeTransport);
begin
  SetLength(FTransports, System.Length(FTransports) + 1);
  FTransports[High(FTransports)] := ATransport;
end;

function TFakeFactory.CreateTransport(
  out AErr: string): TLspTransportBase;
begin
  AErr := '';
  if FCreated >= System.Length(FTransports) then
  begin
    AErr := 'fake: no more transports';
    Exit(nil);
  end;
  Result := FTransports[FCreated];
  Inc(FCreated);
end;

function WaitClientResponse(AClient: TLspClient; ATimeoutMs: Integer;
  out AResponse: TLspClientResponse): Boolean;
var
  LStart: UInt64;
begin
  LStart := GetTickCount64;
  repeat
    if AClient.TryTakeResponse(AResponse) then
      Exit(True);
    MsSleep(10);
  until GetTickCount64 - LStart >= UInt64(ATimeoutMs);
  Result := False;
end;

function WaitClientNotification(AClient: TLspClient; const AMethod: string;
  ATimeoutMs: Integer; out AParams: string): Boolean;
var
  LStart: UInt64;
  LMethod: string;
begin
  LStart := GetTickCount64;
  repeat
    if AClient.TryTakeNotification(LMethod, AParams) then
      if LMethod = AMethod then
        Exit(True);
    MsSleep(10);
  until GetTickCount64 - LStart >= UInt64(ATimeoutMs);
  Result := False;
end;

function WaitSentMethod(ATransport: TFakeTransport; const AMethod: string;
  ATimeoutMs: Integer): Boolean;
var
  LStart: UInt64;
begin
  LStart := GetTickCount64;
  repeat
    if ATransport.HasSentMethod(AMethod) then
      Exit(True);
    MsSleep(10);
  until GetTickCount64 - LStart >= UInt64(ATimeoutMs);
  Result := False;
end;

procedure TestClientHandshakeRequest;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr: string;
  LResp: TLspClientResponse;
  LId: Int64;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Fake.AutoHover := True;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 2000);
  try
    Client.RootUri := 'file:///work';
    CheckTrue(Client.Start(LErr), 'client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'client ready');
    CheckTrue(Pos('"capabilities"', Client.InitResultJson) > 0,
      'initialize result cached');
    CheckTrue(Fake.HasSentText('"rootUri":"file:///work"'),
      'rootUri carried into initialize');
    CheckTrue(Fake.HasSentText('"configuration":true'),
      'workspace.configuration advertised');
    CheckTrue(WaitSentMethod(Fake, 'initialized', 2000),
      'initialized notification sent');

    LId := Client.Request('textDocument/hover',
      '{"textDocument":{"uri":"file:///t.txt"},' +
      '"position":{"line":0,"character":0}}');
    CheckTrue(LId >= 2, 'request id monotonic');
    CheckTrue(WaitClientResponse(Client, 3000, LResp),
      'hover response delivered');
    CheckEqual(LId, LResp.Id, 'response id matches');
    CheckEqual(0, LResp.ErrorCode, 'response success');
    CheckTrue(Pos('fake hover', LResp.ResultJson) > 0, 'hover payload');

    CheckTrue(Client.Notify('textDocument/didOpen',
      '{"textDocument":{"uri":"file:///t.txt"}}'), 'didOpen queued');
    CheckTrue(WaitSentMethod(Fake, 'textDocument/didOpen', 2000),
      'didOpen sent');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientRequestTimeout;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr: string;
  LResp: TLspClientResponse;
  LId: Int64;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Fake.AutoHover := False;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 100);
  try
    CheckTrue(Client.Start(LErr), 'timeout client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'timeout client ready');
    LId := Client.Request('textDocument/hover', '{}');
    CheckTrue(LId > 0, 'timeout request queued');
    CheckTrue(WaitClientResponse(Client, 3000, LResp),
      'timeout response synthesized');
    CheckEqual(LId, LResp.Id, 'timeout id');
    CheckEqual(-32001, LResp.ErrorCode, 'timeout code -32001');
    CheckTrue(Pos('timed out', LResp.ErrorMessage) > 0,
      'timeout message');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientCancel;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr: string;
  LResp: TLspClientResponse;
  LId: Int64;
  LStart: UInt64;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Fake.AutoHover := False;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 10000);
  try
    CheckTrue(Client.Start(LErr), 'cancel client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'cancel client ready');
    LId := Client.Request('textDocument/hover', '{}');
    CheckTrue(WaitSentMethod(Fake, 'textDocument/hover', 2000),
      'hover in flight');
    Client.Cancel(LId);
    CheckTrue(WaitClientResponse(Client, 2000, LResp),
      'cancel synthesized response');
    CheckEqual(-32800, LResp.ErrorCode, 'cancel code -32800');
    CheckTrue(WaitSentMethod(Fake, '$/cancelRequest', 2000),
      'cancel notification sent');

    { 晚到的真响应按未知 id 丢弃，不覆盖已合成的取消结果。 }
    Fake.EnqueueBody('{"jsonrpc":"2.0","id":' + IntToStr(LId) +
      ',"result":{"contents":{}}}');
    LStart := GetTickCount64;
    while (Client.UnknownResponses = 0) and
      (GetTickCount64 - LStart < 2000) do
      MsSleep(10);
    CheckTrue(Client.UnknownResponses >= 1, 'late response dropped');
    CheckFalse(Client.TryTakeResponse(LResp), 'no duplicate response');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientStopPending;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr: string;
  LResp: TLspClientResponse;
  LId: Int64;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Fake.AutoHover := False;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 10000);
  try
    CheckTrue(Client.Start(LErr), 'stop client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'stop client ready');
    LId := Client.Request('textDocument/hover', '{}');
    CheckTrue(WaitSentMethod(Fake, 'textDocument/hover', 2000),
      'pending request in flight');
    Client.Stop;
    CheckTrue(Client.WaitStopped(4000), 'client stopped');
    CheckEqual(Int64(Ord(lcsStopped)), Int64(Ord(Client.State)),
      'stopped state');
    CheckTrue(WaitSentMethod(Fake, 'shutdown', 2000), 'shutdown sent');
    CheckTrue(WaitSentMethod(Fake, 'exit', 2000), 'exit sent');
    CheckTrue(WaitClientResponse(Client, 2000, LResp),
      'pending synthesized on stop');
    CheckEqual(LId, LResp.Id, 'stopped pending id');
    CheckEqual(-32002, LResp.ErrorCode, 'stopped pending code');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientRestart;
var
  Factory: TFakeFactory;
  Fake1, Fake2: TFakeTransport;
  Client: TLspClient;
  LErr, LParams: string;
begin
  Factory := TFakeFactory.Create;
  Fake1 := TFakeTransport.Create;
  Fake1.AutoRespond := True;
  Fake1.ExitAfterInitialize := True;
  Fake2 := TFakeTransport.Create;
  Fake2.AutoRespond := True;
  Factory.Add(Fake1);
  Factory.Add(Fake2);
  Client := TLspClient.Create(Factory, 5000);
  try
    Client.AutoRestart := True;
    CheckTrue(Client.Start(LErr), 'restart client starts: ' + LErr);
    CheckTrue(WaitClientNotification(Client, 'code888/serverRestarted',
      6000, LParams), 'restart notification');
    CheckTrue(Pos('"attempt"', LParams) > 0, 'restart attempt payload');
    CheckTrue(Client.WaitReady(3000), 'client ready after restart');
    CheckEqual(2, Factory.Created, 'two transports created');
    CheckEqual(1, Client.RestartCount, 'restart counted');
    CheckTrue(Fake2.HasSentMethod('initialize'), 'second initialize sent');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientHandshakeTimeout;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr: string;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := False;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 1000);
  try
    Client.InitTimeoutMs := 150;
    CheckTrue(Client.Start(LErr), 'init-timeout starts: ' + LErr);
    CheckFalse(Client.WaitReady(2000), 'init-timeout not ready');
    CheckEqual(Int64(Ord(lcsFailed)), Int64(Ord(Client.State)),
      'init-timeout failed state');
    CheckTrue(Pos('timeout', Client.LastError) > 0, 'init-timeout reason');
  finally
    Client.Stop;
    Client.WaitStopped(2000);
    Client.Free;
  end;
end;

procedure TestClientBadFrameAndServerRequest;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr, LParams: string;
  LStart: UInt64;
  LSeenDiagnostics: Boolean;
  LMethod: string;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 5000);
  try
    CheckTrue(Client.Start(LErr), 'bad-frame client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'bad-frame client ready');
    Fake.EnqueueBody('not json at all');
    Fake.EnqueueBody('{"jsonrpc":"2.0","id":77,' +
      '"method":"workspace/configuration","params":{"items":[]}}');
    Fake.EnqueueBody('{"jsonrpc":"2.0",' +
      '"method":"textDocument/publishDiagnostics",' +
      '"params":{"uri":"file:///t.txt","diagnostics":[]}}');

    LStart := GetTickCount64;
    LSeenDiagnostics := False;
    while (GetTickCount64 - LStart < 3000) and (not LSeenDiagnostics) do
      if Client.TryTakeNotification(LMethod, LParams) then
        if LMethod = 'textDocument/publishDiagnostics' then
          LSeenDiagnostics := True;
    CheckTrue(LSeenDiagnostics, 'diagnostics notification delivered');
    CheckTrue(Client.BadFrames >= 1, 'bad frame counted');
    CheckTrue(Fake.HasSentText('"id":77'), 'server request answered');
    CheckTrue(Fake.HasSentText('"result":[]'),
      'workspace/configuration answered with empty array');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientStringIdServerRequest;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr, LMethod, LParams: string;
  LStart: UInt64;
  LSeen: Boolean;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 5000);
  try
    CheckTrue(Client.Start(LErr), 'string-id client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'string-id client ready');
    Fake.EnqueueBody('{"jsonrpc":"2.0","id":"cfg-1",' +
      '"method":"workspace/configuration",' +
      '"params":{"items":[{},{"key":"x"},{}]}}');

    LStart := GetTickCount64;
    while (not Fake.HasSentText('"id":"cfg-1"')) and
      (GetTickCount64 - LStart < 3000) do
      MsSleep(10);
    CheckTrue(Fake.HasSentText('"id":"cfg-1"'),
      'string id echoed in response');
    CheckTrue(Fake.HasSentText('"result":[null,null,null]'),
      'workspace/configuration answered one null per item');

    LSeen := False;
    LStart := GetTickCount64;
    while (GetTickCount64 - LStart < 3000) and (not LSeen) do
      if Client.TryTakeNotification(LMethod, LParams) then
        if LMethod = 'code888/serverRequest' then
        begin
          CheckTrue(Pos('"id":"cfg-1"', LParams) > 0,
            'serverRequest notification keeps string id');
          LSeen := True;
        end;
    CheckTrue(LSeen, 'serverRequest notification delivered');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestClientNotificationCap;
var
  Factory: TFakeFactory;
  Fake: TFakeTransport;
  Client: TLspClient;
  LErr, LMethod, LParams: string;
  LI, LTaken: Integer;
  LStart: UInt64;
begin
  Factory := TFakeFactory.Create;
  Fake := TFakeTransport.Create;
  Fake.AutoRespond := True;
  Factory.Add(Fake);
  Client := TLspClient.Create(Factory, 5000);
  try
    CheckTrue(Client.Start(LErr), 'cap client starts: ' + LErr);
    CheckTrue(Client.WaitReady(3000), 'cap client ready');
    for LI := 1 to 400 do
      Fake.EnqueueBody('{"jsonrpc":"2.0",' +
        '"method":"textDocument/publishDiagnostics",' +
        '"params":{"seq":' + IntToStr(LI) + '}}');
    LStart := GetTickCount64;
    while (Fake.PendingInbox > 0) and (GetTickCount64 - LStart < 5000) do
      MsSleep(10);
    MsSleep(100);
    LTaken := 0;
    while Client.TryTakeNotification(LMethod, LParams) do
      Inc(LTaken);
    CheckTrue(LTaken <= 256, 'notification queue capped');
    CheckTrue(Client.NotificationDropped >= 100,
      'notification drops counted: ' + IntToStr(Client.NotificationDropped));
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

procedure TestEnvelopeDispatch;
var
  LKind: TLspEnvelopeKind;
  LId: Int64;
  LIdJson, LMethod, LParams, LResult, LError: string;
begin
  CheckTrue(LspParseEnvelope(
    '{"jsonrpc":"2.0","id":7,"result":{"ok":true}}', LKind, LId, LMethod,
    LParams, LResult, LError), 'envelope response parses');
  CheckEqual(Int64(Ord(lekResponse)), Int64(Ord(LKind)), 'response kind');
  CheckEqual(Int64(7), LId, 'response id');
  CheckTrue(Pos('"ok"', LResult) > 0, 'response result');

  CheckTrue(LspParseEnvelope(
    '{"jsonrpc":"2.0","id":8,"error":{"code":-32601,"message":"no"}}', LKind,
    LId, LMethod, LParams, LResult, LError), 'envelope error parses');
  CheckEqual(Int64(Ord(lekResponse)), Int64(Ord(LKind)), 'error kind response');
  CheckTrue(Pos('-32601', LError) > 0, 'error payload');

  CheckTrue(LspParseEnvelope(
    '{"jsonrpc":"2.0","id":9,"method":"workspace/configuration",' +
    '"params":{"items":[]}}', LKind, LId, LMethod, LParams, LResult, LError),
    'envelope server request parses');
  CheckEqual(Int64(Ord(lekRequest)), Int64(Ord(LKind)), 'request kind');
  CheckEqual(Int64(9), LId, 'request id');
  CheckEqual('workspace/configuration', LMethod, 'request method');
  CheckTrue(Pos('"items"', LParams) > 0, 'request params');

  CheckTrue(LspParseEnvelope(
    '{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics",' +
    '"params":{"uri":"file:///t"}}', LKind, LId, LMethod, LParams, LResult,
    LError), 'envelope notification parses');
  CheckEqual(Int64(Ord(lekNotification)), Int64(Ord(LKind)),
    'notification kind');
  CheckEqual('textDocument/publishDiagnostics', LMethod,
    'notification method');

  { 服务器请求允许 string id：原始 JSON 必须保真，不能强转成 0。 }
  CheckTrue(LspParseEnvelopeEx(
    '{"jsonrpc":"2.0","id":"cfg-1","method":"workspace/configuration",' +
    '"params":{"items":[]}}', LKind, LId, LIdJson, LMethod, LParams, LResult,
    LError), 'string id request parses');
  CheckEqual(Int64(Ord(lekRequest)), Int64(Ord(LKind)),
    'string id request kind');
  CheckEqual('"cfg-1"', LIdJson, 'string id raw preserved');
  CheckEqual('workspace/configuration', LMethod, 'string id method');

  CheckFalse(LspParseEnvelope('not json', LKind, LId, LMethod, LParams,
    LResult, LError), 'invalid JSON rejected');
  CheckTrue(LspParseEnvelope('{"jsonrpc":"2.0"}', LKind, LId, LMethod, LParams,
    LResult, LError), 'empty object parses as envelope');
  CheckEqual(Int64(Ord(lekInvalid)), Int64(Ord(LKind)),
    'empty object invalid kind');
end;

procedure TestOutboundQueuePolicy;
var
  Q: TLspOutboundQueue;
  LItem, LOut: TLspOutboundItem;
  LI: Integer;
begin
  Q := TLspOutboundQueue.Create(4);
  try
    for LI := 1 to 4 do
    begin
      LItem := Default(TLspOutboundItem);
      LItem.Method := 'm' + IntToStr(LI);
      LItem.Frame := 'f' + IntToStr(LI);
      CheckTrue(Q.Push(LItem), 'queue accepts under cap');
    end;
    CheckEqual(4, Q.Count, 'queue full');
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'm5';
    CheckFalse(Q.Push(LItem), 'push over cap rejected');
    CheckTrue(Q.PushOrDropOldest(LItem), 'drop-oldest accepts');
    CheckEqual(Int64(1), Q.Dropped, 'drop counted');
    CheckTrue(Q.Pop(LOut), 'queue pops');
    CheckEqual('m2', LOut.Method, 'oldest non-lifecycle dropped');

    { 生命周期帧不丢：满队且只剩生命周期时不接受新非生命周期帧。 }
    Q.Clear;
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'initialize';
    LItem.Frame := 'init';
    CheckTrue(Q.Push(LItem), 'lifecycle pushed');
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'initialized';
    LItem.Frame := 'init2';
    CheckTrue(Q.Push(LItem), 'second lifecycle pushed');
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'textDocument/didOpen';
    LItem.Frame := 'open';
    CheckTrue(Q.Push(LItem), 'didOpen pushed');
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'textDocument/didClose';
    LItem.Frame := 'close';
    CheckTrue(Q.Push(LItem), 'didClose pushed');
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'textDocument/didChange';
    LItem.Frame := 'change';
    CheckFalse(Q.PushOrDropOldest(LItem),
      'document lifecycle frames are protected');
    Q.Clear;

    { 版本合并：同 key 只留最新帧。 }
    LItem := Default(TLspOutboundItem);
    LItem.Method := 'textDocument/didChange';
    LItem.MergeKey := 'file:///t';
    LItem.Version := 1;
    LItem.Frame := 'v1';
    CheckTrue(Q.PushVersioned(LItem), 'version v1 queued');
    LItem.Version := 2;
    LItem.Frame := 'v2';
    CheckTrue(Q.PushVersioned(LItem), 'version v2 merges');
    CheckEqual(1, Q.Count, 'merged to one frame');
    CheckTrue(Q.Pop(LOut), 'merged pop');
    CheckEqual('v2', LOut.Frame, 'newest frame kept');
    LItem.Version := 1;
    LItem.Frame := 'v1';
    CheckTrue(Q.PushVersioned(LItem), 'stale version handled');
    CheckEqual(0, Q.Count, 'stale version not queued');
  finally
    Q.Free;
  end;
end;

procedure TestResponseNotificationQueuePolicy;
var
  RQ: TLspResponseQueue;
  NQ: TLspNotificationQueue;
  R, ROut: TLspClientResponse;
  N, NOut: TLspNotificationItem;
  LI: Integer;
begin
  RQ := TLspResponseQueue.Create(2);
  try
    for LI := 1 to 3 do
    begin
      R := Default(TLspClientResponse);
      R.Id := LI;
      RQ.Push(R);
    end;
    CheckEqual(2, RQ.Count, 'response queue capped');
    CheckEqual(Int64(1), RQ.Dropped, 'response drop counted');
    CheckTrue(RQ.Pop(ROut), 'response pop');
    CheckEqual(Int64(2), ROut.Id, 'oldest response dropped');
  finally
    RQ.Free;
  end;

  NQ := TLspNotificationQueue.Create(2);
  try
    for LI := 1 to 3 do
    begin
      N := Default(TLspNotificationItem);
      N.Method := 'n' + IntToStr(LI);
      NQ.Push(N);
    end;
    CheckEqual(2, NQ.Count, 'notification queue capped');
    CheckEqual(Int64(1), NQ.Dropped, 'notification drop counted');
    CheckTrue(NQ.Pop(NOut), 'notification pop');
    CheckEqual('n2', NOut.Method, 'oldest notification dropped');
  finally
    NQ.Free;
  end;
end;

procedure TestClientRealFakeServer;
var
  Factory: ILspTransportFactory;
  Client: TLspClient;
  LErr, LParams: string;
  LResp: TLspClientResponse;
  LId: Int64;
begin
  Factory := TLspStdioTransportFactory.Create(PythonExe,
    [LspFakeServerPath, '--mode', 'ok']);
  Client := TLspClient.Create(Factory, 3000);
  try
    CheckTrue(Client.Start(LErr), 'real client starts: ' + LErr);
    CheckTrue(Client.WaitReady(5000), 'real client ready');
    CheckTrue(Pos('hoverProvider', Client.InitResultJson) > 0,
      'real initialize result cached');

    LId := Client.Request('textDocument/hover',
      '{"textDocument":{"uri":"file:///t.txt"},' +
      '"position":{"line":0,"character":0}}');
    CheckTrue(LId > 0, 'real request queued');
    CheckTrue(WaitClientResponse(Client, 4000, LResp),
      'real hover response');
    CheckEqual(LId, LResp.Id, 'real response id');
    CheckEqual(0, LResp.ErrorCode, 'real response success');
    CheckTrue(Pos('fake hover', LResp.ResultJson) > 0, 'real hover payload');

    CheckTrue(Client.Notify('textDocument/didOpen',
      '{"textDocument":{"uri":"file:///t.txt","languageId":"text",' +
      '"version":1,"text":"x"}}'), 'real didOpen queued');
    CheckTrue(WaitClientNotification(Client, 'textDocument/publishDiagnostics',
      4000, LParams), 'real diagnostics notification');
    CheckTrue(Pos('fake diagnostic', LParams) > 0, 'real diagnostics payload');

    Client.Stop;
    CheckTrue(Client.WaitStopped(5000), 'real client stopped');
    CheckEqual(Int64(Ord(lcsStopped)), Int64(Ord(Client.State)),
      'real stopped state');
  finally
    Client.Stop;
    Client.WaitStopped(5000);
    Client.Free;
  end;
end;

procedure TestClientStartStopCycles;
var
  Factory: TFakeFactory;
  Fake1, Fake2, Fake3: TFakeTransport;
  Client: TLspClient;
  LErr: string;
  LI: Integer;
begin
  Factory := TFakeFactory.Create;
  Fake1 := TFakeTransport.Create;
  Fake1.AutoRespond := True;
  Fake2 := TFakeTransport.Create;
  Fake2.AutoRespond := True;
  Fake3 := TFakeTransport.Create;
  Fake3.AutoRespond := True;
  Factory.Add(Fake1);
  Factory.Add(Fake2);
  Factory.Add(Fake3);
  Client := TLspClient.Create(Factory, 2000);
  try
    for LI := 1 to 3 do
    begin
      CheckTrue(Client.Start(LErr), 'cycle start ' + IntToStr(LI) + ': ' + LErr);
      CheckTrue(Client.WaitReady(3000), 'cycle ready ' + IntToStr(LI));
      Client.Stop;
      CheckTrue(Client.WaitStopped(4000), 'cycle stopped ' + IntToStr(LI));
      CheckEqual(Int64(Ord(lcsStopped)), Int64(Ord(Client.State)),
        'cycle state ' + IntToStr(LI));
    end;
    CheckEqual(3, Factory.Created, 'three transports over three cycles');
  finally
    Client.Stop;
    Client.WaitStopped(4000);
    Client.Free;
  end;
end;

{ ── T6.1 L4：假 client + 编辑器桥 ── }

type
  TFakeLspNote = record
    Method: string;
    ParamsJson: string;
  end;

  TFakeLspClient = class(TLspClientBase)
  private
    FState: TLspClientState;
    FInit: string;
    FLastError: string;
    FSentMethods: array of string;
    FSentParams: array of string;
    FNotes: array of TFakeLspNote;
    FNoteHead: Integer;
    FResps: array of TLspClientResponse;
    FRespHead: Integer;
    FNextId: Int64;
    FSessionGeneration: Int64;
  public
    AllowNotify: Boolean;
    constructor Create;
    function Start(out AErr: string): Boolean; override;
    procedure Stop; override;
    function WaitReady(ATimeoutMs: Int32): Boolean; override;
    function WaitStopped(ATimeoutMs: Int32): Boolean; override;
    function State: TLspClientState; override;
    function Request(const AMethod, AParamsJson: string): Int64; override;
    procedure Cancel(ARequestId: Int64); override;
    function NotifyExact(const AMethod, AParamsJson: string): Boolean; override;
    function TryTakeResponse(out AResponse: TLspClientResponse): Boolean; override;
    function TryTakeNotification(out AMethod, AParamsJson: string): Boolean; override;
    function InitResultJson: string; override;
    function LastError: string; override;
    function SessionGeneration: Int64; override;
    procedure SetState(AState: TLspClientState);
    procedure BumpGeneration;
    procedure SetInit(const AInit: string);
    procedure PushNotification(const AMethod, AParamsJson: string);
    procedure PushResponse(const AResponse: TLspClientResponse);
    function SentCount: Integer;
    function CountSent(const AMethod: string): Integer;
    function SentMethodAt(AIndex: Integer): string;
    function SentParamsAt(AIndex: Integer): string;
    function LastParams(const AMethod: string): string;
  end;

constructor TFakeLspClient.Create;
begin
  inherited Create;
  FState := lcsStopped;
  FInit := '';
  FLastError := '';
  FSentMethods := nil;
  FSentParams := nil;
  FNotes := nil;
  FNoteHead := 0;
  FResps := nil;
  FRespHead := 0;
  FNextId := 2;
  FSessionGeneration := 0;
  AllowNotify := True;
end;

function TFakeLspClient.Start(out AErr: string): Boolean;
begin
  AErr := '';
  FState := lcsReady;
  Result := True;
end;

procedure TFakeLspClient.Stop;
begin
  FState := lcsStopped;
end;

function TFakeLspClient.WaitReady(ATimeoutMs: Int32): Boolean;
begin
  Result := FState = lcsReady;
end;

function TFakeLspClient.WaitStopped(ATimeoutMs: Int32): Boolean;
begin
  Result := FState in [lcsStopped, lcsFailed];
end;

function TFakeLspClient.State: TLspClientState;
begin
  Result := FState;
end;

function TFakeLspClient.Request(const AMethod,
  AParamsJson: string): Int64;
begin
  Result := FNextId;
  Inc(FNextId);
end;

procedure TFakeLspClient.Cancel(ARequestId: Int64);
begin
end;

function TFakeLspClient.NotifyExact(const AMethod,
  AParamsJson: string): Boolean;
begin
  if not AllowNotify then
    Exit(False);
  SetLength(FSentMethods, System.Length(FSentMethods) + 1);
  SetLength(FSentParams, System.Length(FSentParams) + 1);
  FSentMethods[High(FSentMethods)] := AMethod;
  FSentParams[High(FSentParams)] := AParamsJson;
  Result := True;
end;

function TFakeLspClient.TryTakeResponse(
  out AResponse: TLspClientResponse): Boolean;
begin
  AResponse := Default(TLspClientResponse);
  if FRespHead >= System.Length(FResps) then
    Exit(False);
  AResponse := FResps[FRespHead];
  Inc(FRespHead);
  Result := True;
end;

function TFakeLspClient.TryTakeNotification(out AMethod,
  AParamsJson: string): Boolean;
begin
  AMethod := '';
  AParamsJson := '';
  if FNoteHead >= System.Length(FNotes) then
    Exit(False);
  AMethod := FNotes[FNoteHead].Method;
  AParamsJson := FNotes[FNoteHead].ParamsJson;
  Inc(FNoteHead);
  Result := True;
end;

function TFakeLspClient.InitResultJson: string;
begin
  Result := FInit;
end;

function TFakeLspClient.LastError: string;
begin
  Result := FLastError;
end;

function TFakeLspClient.SessionGeneration: Int64;
begin
  Result := FSessionGeneration;
end;

procedure TFakeLspClient.BumpGeneration;
begin
  Inc(FSessionGeneration);
end;

procedure TFakeLspClient.SetState(AState: TLspClientState);
begin
  FState := AState;
end;

procedure TFakeLspClient.SetInit(const AInit: string);
begin
  FInit := AInit;
end;

procedure TFakeLspClient.PushNotification(const AMethod,
  AParamsJson: string);
begin
  SetLength(FNotes, System.Length(FNotes) + 1);
  FNotes[High(FNotes)].Method := AMethod;
  FNotes[High(FNotes)].ParamsJson := AParamsJson;
end;

procedure TFakeLspClient.PushResponse(const AResponse: TLspClientResponse);
begin
  SetLength(FResps, System.Length(FResps) + 1);
  FResps[High(FResps)] := AResponse;
end;

function TFakeLspClient.SentCount: Integer;
begin
  Result := System.Length(FSentMethods);
end;

function TFakeLspClient.CountSent(const AMethod: string): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to High(FSentMethods) do
    if FSentMethods[LI] = AMethod then
      Inc(Result);
end;

function TFakeLspClient.SentMethodAt(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FSentMethods)) then
    Result := FSentMethods[AIndex]
  else
    Result := '';
end;

function TFakeLspClient.SentParamsAt(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FSentParams)) then
    Result := FSentParams[AIndex]
  else
    Result := '';
end;

function TFakeLspClient.LastParams(const AMethod: string): string;
var
  LI: Integer;
begin
  Result := '';
  for LI := 0 to High(FSentMethods) do
    if FSentMethods[LI] = AMethod then
      Result := FSentParams[LI];
end;

procedure TestLspUtf16AndApply;
var
  LNew: string;
  LRes: TLspApplyResult;
begin
  CheckEqual(Int64(0), Int64(LspUtf16ColOfByte('abc', 0)), 'utf16 ascii 0');
  CheckEqual(Int64(3), Int64(LspUtf16ColOfByte('abc', 3)), 'utf16 ascii 3');
  CheckEqual(Int64(1), Int64(LspUtf16ColOfByte(#$E4#$B8#$AD, 3)),
    'utf16 CJK one unit');
  CheckEqual(Int64(2), Int64(LspUtf16ColOfByte('a' + #$E4#$B8#$AD, 4)),
    'utf16 ascii + CJK');
  { U+1F600 = F0 9F 98 80 → 2 UTF-16 code units。 }
  CheckEqual(Int64(2), Int64(LspUtf16ColOfByte(#$F0#$9F#$98#$80, 4)),
    'utf16 emoji surrogate pair');
  CheckEqual(Int64(3),
    Int64(LspUtf16ColOfByte('a' + #$F0#$9F#$98#$80 + 'b', 5)),
    'utf16 ascii + emoji');
  CheckEqual(Int64(4),
    Int64(LspUtf16ColOfByte('a' + #$F0#$9F#$98#$80 + 'b', 6)),
    'utf16 ascii + emoji + ascii');
  { e + U+0301（combining）是两个码位 → 2 units。 }
  CheckEqual(Int64(2),
    Int64(LspUtf16ColOfByte('e' + #$CC#$81, 3)), 'utf16 combining');
  CheckEqual(Int64(3), Int64(LspUtf16ColOfByte('abc', 99)),
    'utf16 clamps overlong');

  LRes := LspApplyByteChange('abc', EditorLspChangeMake(1, 1, 'X'), LNew);
  CheckEqual(Int64(Ord(larApplied)), Int64(Ord(LRes)), 'apply replace ok');
  CheckEqual('aXc', LNew, 'apply replace text');
  LRes := LspApplyByteChange('abc', EditorLspChangeMake(3, 0, 'Z'), LNew);
  CheckEqual('abcZ', LNew, 'apply insert tail');
  LRes := LspApplyByteChange('abc', EditorLspChangeMake(1, 2, ''), LNew);
  CheckEqual('a', LNew, 'apply delete range');
  LRes := LspApplyByteChange('abc', EditorLspChangeMake(4, 0, 'x'), LNew);
  CheckEqual(Int64(Ord(larInvalidRange)), Int64(Ord(LRes)),
    'apply overlong range rejected');
  LRes := LspApplyByteChange(#$E4#$B8#$AD, EditorLspChangeMake(2, 0, 'x'),
    LNew);
  CheckEqual(Int64(Ord(larInvalidUtf8)), Int64(Ord(LRes)),
    'apply split codepoint rejected');
  LRes := LspApplyByteChange(#$E4#$B8#$AD, EditorLspChangeMake(0, 1, 'x'),
    LNew);
  CheckEqual(Int64(Ord(larInvalidUtf8)), Int64(Ord(LRes)),
    'apply partial first byte rejected');

  CheckTrue(Pos('"start":{"line":0,"character":1}',
    LspRangeJson('a' + #$E4#$B8#$AD, 1, 4)) > 0,
    'range start ascii');
  CheckTrue(Pos('"end":{"line":0,"character":2}',
    LspRangeJson('a' + #$E4#$B8#$AD, 1, 4)) > 0,
    'range end CJK');
  CheckTrue(Pos('"character":1',
    LspRangeJson('a' + #$F0#$9F#$98#$80 + 'b', 1, 5)) > 0,
    'range emoji start');
  CheckTrue(Pos('"character":3',
    LspRangeJson('a' + #$F0#$9F#$98#$80 + 'b', 1, 5)) > 0,
    'range emoji end');

  { 多行：行号与行内 UTF-16 列都要正确，不是固定 line 0。 }
  CheckTrue(Pos('"start":{"line":0,"character":1}',
    LspRangeJson('ab' + #10 + 'cd', 1, 3)) > 0, 'range multiline start');
  CheckTrue(Pos('"end":{"line":1,"character":0}',
    LspRangeJson('ab' + #10 + 'cd', 1, 3)) > 0, 'range multiline end');
  CheckTrue(Pos('"end":{"line":2,"character":1}',
    LspRangeJson('a' + #10 + 'b' + #10 + 'cd', 0, 5)) > 0,
    'range two newlines');
  { CRLF：偏移落在 \r / \n 上都算上一行行尾。 }
  CheckTrue(Pos('"end":{"line":1,"character":0}',
    LspRangeJson('ab' + #13#10 + 'cd', 1, 4)) > 0, 'range CRLF end');
  CheckTrue(Pos('"end":{"line":0,"character":2}',
    LspRangeJson('ab' + #13#10 + 'cd', 1, 2)) > 0, 'range CRLF at CR');
  { 孤立 \r 也是换行。 }
  CheckTrue(Pos('"start":{"line":1,"character":0}',
    LspRangeJson('ab' + #13 + 'cd', 3, 5)) > 0, 'range lone CR line');
  { 跨行 + emoji：第二行行内 UTF-16 列按 surrogate 计。 }
  CheckTrue(Pos('"end":{"line":1,"character":2}',
    LspRangeJson('x' + #10 + #$F0#$9F#$98#$80 + 'y', 0, 6)) > 0,
    'range multiline emoji');
  { 偏移落在码位中间：钳到码位起点（fail-soft，不抛异常）。 }
  CheckTrue(Pos('"character":1',
    LspRangeJson('a' + #$F0#$9F#$98#$80, 3, 3)) > 0,
    'range split codepoint clamps');
end;

procedure TestLspCapabilitiesParse;
var
  LInit: string;
  LCaps: TEditorLspCapabilities;
begin
  LInit := '{"capabilities":{"completionProvider":{"triggerCharacters":["."]},' +
    '"hoverProvider":true,"signatureHelpProvider":{},"definitionProvider":true,' +
    '"referencesProvider":true,"renameProvider":true,"codeActionProvider":true,' +
    '"documentFormattingProvider":true,"semanticTokensProvider":{},"inlayHintProvider":{},' +
    '"diagnosticProvider":{"interFileDependencies":true},"unknownProvider":true,' +
    '"workspace":{"workspaceFolders":true}}}';
  LCaps := LspCapabilitiesFromInitialize(LInit);
  CheckTrue(elcCompletion in LCaps, 'cap completion');
  CheckTrue(elcHover in LCaps, 'cap hover');
  CheckTrue(elcSignature in LCaps, 'cap signature');
  CheckTrue(elcDefinition in LCaps, 'cap definition');
  CheckTrue(elcReferences in LCaps, 'cap references');
  CheckTrue(elcRename in LCaps, 'cap rename');
  CheckTrue(elcCodeAction in LCaps, 'cap codeAction');
  CheckTrue(elcFormat in LCaps, 'cap format');
  CheckTrue(elcSemanticTokens in LCaps, 'cap semanticTokens');
  CheckTrue(elcInlayHints in LCaps, 'cap inlayHints');
  CheckTrue(elcDiagnostics in LCaps, 'cap diagnostics');

  LCaps := LspCapabilitiesFromInitialize(
    '{"capabilities":{"hoverProvider":false,"definitionProvider":true}}');
  CheckFalse(elcHover in LCaps, 'cap false provider ignored');
  CheckTrue(elcDefinition in LCaps, 'cap true provider kept');
  CheckTrue(LspCapabilitiesFromInitialize('') = [], 'cap empty init');
  CheckTrue(LspCapabilitiesFromInitialize('not json') = [], 'cap bad json');

  CheckEqual('file:///a/b%20c.pas', LspPathToUri('/a/b c.pas'), 'uri space');
  CheckEqual('file:///C:/x/y.pas', LspPathToUri('C:\x\y.pas'), 'uri windows');
end;

procedure TestBridgeOpenChangeSaveClose;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    CheckTrue(elcHover in Port.Capabilities, 'bridge caps from init');

    Port.DidOpen('a.pas', 'abc', 'pascal');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'bridge didOpen sent once');
    CheckTrue(Pos('"text":"abc"', Fake.LastParams('textDocument/didOpen')) > 0,
      'bridge didOpen carries text');
    CheckTrue(Pos('"languageId":"pascal"', Fake.LastParams(
      'textDocument/didOpen')) > 0, 'bridge didOpen carries language');

    Port.DidChange('a.pas', 1, EditorLspChangeMake(1, 1, 'X'));
    CheckEqual(1, Fake.CountSent('textDocument/didChange'),
      'bridge didChange sent');
    CheckTrue(Pos('"start":{"line":0,"character":1}',
      Fake.LastParams('textDocument/didChange')) > 0, 'bridge range start');
    CheckTrue(Pos('"end":{"line":0,"character":2}',
      Fake.LastParams('textDocument/didChange')) > 0, 'bridge range end');
    CheckTrue(Pos('"text":"X"', Fake.LastParams('textDocument/didChange')) > 0,
      'bridge change text');

    Port.DidSave('a.pas');
    CheckEqual(1, Fake.CountSent('textDocument/didSave'), 'bridge didSave');
    Port.DidClose('a.pas');
    CheckEqual(1, Fake.CountSent('textDocument/didClose'), 'bridge didClose');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeUtf16Changes;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('u.pas', 'a' + #$E4#$B8#$AD + #$F0#$9F#$98#$80 + 'z',
      'text');
    Port.DidChange('u.pas', 1, EditorLspChangeMake(1, 3, 'X'));
    LParams := Fake.LastParams('textDocument/didChange');
    CheckTrue(Pos('"start":{"line":0,"character":1}', LParams) > 0,
      'utf16 change start');
    CheckTrue(Pos('"end":{"line":0,"character":2}', LParams) > 0,
      'utf16 change end (CJK one unit)');

    { 影子现在是 aX😀z；emoji 从 0-based byte 2 起，占 4 字节/2 units。 }
    Port.DidChange('u.pas', 2, EditorLspChangeMake(2, 4, 'Y'));
    LParams := Fake.LastParams('textDocument/didChange');
    CheckTrue(Pos('"start":{"line":0,"character":2}', LParams) > 0,
      'utf16 emoji change start');
    CheckTrue(Pos('"end":{"line":0,"character":4}', LParams) > 0,
      'utf16 emoji change end surrogate');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeMultiLineChange;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    { 删除 "b\nc"（byte 1..3）插入 "X"：range 必须跨 line 0→1。 }
    Port.DidOpen('m.pas', 'abc' + #10 + 'def', 'text');
    Port.DidChange('m.pas', 1, EditorLspChangeMake(1, 3, 'X'));
    LParams := Fake.LastParams('textDocument/didChange');
    CheckTrue(Pos('"start":{"line":0,"character":1}', LParams) > 0,
      'bridge multiline start');
    CheckTrue(Pos('"end":{"line":1,"character":0}', LParams) > 0,
      'bridge multiline end');

    { CRLF 文档：删除 "b\r\nc" 同样跨行。 }
    Port.DidOpen('w.pas', 'ab' + #13#10 + 'cd', 'text');
    Port.DidChange('w.pas', 1, EditorLspChangeMake(1, 3, 'Y'));
    LParams := Fake.LastParams('textDocument/didChange');
    CheckTrue(Pos('"start":{"line":0,"character":1}', LParams) > 0,
      'bridge CRLF start');
    CheckTrue(Pos('"end":{"line":1,"character":0}', LParams) > 0,
      'bridge CRLF end');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeLifecycle;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LMethod, LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    { 幂等：同内容重复 DidOpen 不再发 didOpen。 }
    Port.DidOpen('a.pas', 'abc', 'text');
    Port.DidOpen('a.pas', 'abc', 'text');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'repeat didOpen is idempotent');

    { 关闭入队失败：保留墓碑，不立即移除；恢复后补发 didClose 并移除。 }
    Fake.AllowNotify := False;
    Port.DidClose('a.pas');
    CheckEqual(0, Fake.CountSent('textDocument/didClose'),
      'close not sent while queue full');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'close failure keeps doc tombstone');
    Fake.AllowNotify := True;
    CheckFalse(Port.TryTakeNotification(LMethod, LParams),
      'flush tombstone does not fabricate notification');
    CheckEqual(1, Fake.CountSent('textDocument/didClose'),
      'tombstone close retried');
    Port.DidOpen('a.pas', 'abc', 'text');
    CheckEqual(2, Fake.CountSent('textDocument/didOpen'),
      'reopen after removed close sends fresh didOpen');
    CheckEqual(1, Fake.CountSent('textDocument/didClose'),
      'reopen after close removal needs no extra didClose');

    { 关闭失败后同路径重开：必须先 didClose 再 didOpen。 }
    Fake.AllowNotify := False;
    Port.DidClose('a.pas');
    Fake.AllowNotify := True;
    Port.DidOpen('a.pas', 'xyz', 'text');
    CheckEqual(2, Fake.CountSent('textDocument/didClose'),
      'reopen after failed close sends didClose');
    CheckEqual(3, Fake.CountSent('textDocument/didOpen'),
      'reopen after failed close sends didOpen');
    CheckEqual('textDocument/didClose', Fake.SentMethodAt(Fake.SentCount - 2),
      'close precedes reopen');
    CheckEqual('textDocument/didOpen', Fake.SentMethodAt(Fake.SentCount - 1),
      'reopen follows close');

    { didSave 入队失败只计数，不把文档标记为未开（避免重复 didOpen）。 }
    Fake.AllowNotify := False;
    Port.DidSave('a.pas');
    Fake.AllowNotify := True;
    Port.DidSave('a.pas');
    CheckEqual(3, Fake.CountSent('textDocument/didOpen'),
      'save failure does not duplicate didOpen');
    CheckEqual(1, Fake.CountSent('textDocument/didSave'),
      'save retried after queue recovers');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeCloseWhileNotReady;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LMethod, LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsHandshake);
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('n.pas', 'abc', 'text');
    Port.DidClose('n.pas');
    Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
    Fake.SetState(lcsReady);
    CheckTrue(elcHover in Port.Capabilities, 'not-ready close: caps ready');
    CheckEqual(0, Fake.CountSent('textDocument/didOpen'),
      'closed before ready is never opened');
    CheckEqual(0, Fake.CountSent('textDocument/didClose'),
      'closed before ready needs no didClose');
    CheckFalse(Port.TryTakeNotification(LMethod, LParams),
      'no synthetic notification');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeRestartDropsClosedTombstone;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LMethod, LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('r.pas', 'abc', 'text');
    Fake.AllowNotify := False;
    Port.DidClose('r.pas'); { 关闭未入队：墓碑 }
    Fake.AllowNotify := True;
    Fake.BumpGeneration;
    Fake.PushNotification('code888/serverRestarted', '{"attempt":1}');
    CheckFalse(Port.TryTakeNotification(LMethod, LParams),
      'restart swallowed');
    CheckEqual(0, Fake.CountSent('textDocument/didClose'),
      'new server gets no stale didClose');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'closed tombstone not replayed after restart');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeRestartReplay;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LBefore: Integer;
  LMethod, LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('a.pas', 'one', 'text');
    Port.DidOpen('b.pas', 'two', 'text');
    CheckEqual(2, Fake.CountSent('textDocument/didOpen'), 'two opens');
    LBefore := Fake.CountSent('textDocument/didOpen');

    Fake.BumpGeneration;
    Fake.PushNotification('code888/serverRestarted', '{"attempt":1}');
    CheckFalse(Port.TryTakeNotification(LMethod, LParams),
      'restart notification swallowed');
    CheckEqual(LBefore + 2, Fake.CountSent('textDocument/didOpen'),
      'both docs replayed after restart');
    CheckTrue(elcHover in Port.Capabilities, 'caps refreshed after restart');

    Fake.PushNotification('textDocument/publishDiagnostics',
      '{"uri":"file:///a.pas"}');
    CheckTrue(Port.TryTakeNotification(LMethod, LParams),
      'diagnostics after restart delivered');
    CheckEqual('textDocument/publishDiagnostics', LMethod,
      'diagnostics method');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeResponsesAndFilters;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LResp: TLspClientResponse;
  LId: Int64;
  LPayload, LMethod, LParams: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    LResp := Default(TLspClientResponse);
    LResp.Id := 7;
    LResp.ErrorCode := -32001;
    LResp.ErrorMessage := 'Request timed out';
    Fake.PushResponse(LResp);
    CheckTrue(Port.TryTakeResponse(LId, LPayload), 'bridge error response');
    CheckEqual(Int64(7), LId, 'bridge error id');
    CheckTrue(Pos('"code":-32001', LPayload) > 0, 'bridge error code');
    CheckTrue(Pos('Request timed out', LPayload) > 0, 'bridge error message');

    Fake.PushNotification('code888/serverRequest',
      '{"method":"workspace/configuration"}');
    Fake.PushNotification('textDocument/publishDiagnostics', '{"uri":"u"}');
    CheckTrue(Port.TryTakeNotification(LMethod, LParams),
      'serverRequest filtered, next notification kept');
    CheckEqual('textDocument/publishDiagnostics', LMethod,
      'filtered notification method');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeNotReady;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LId: Int64;
  LPayload: string;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsHandshake);
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('a.pas', 'abc', 'text');
    CheckEqual(0, Fake.CountSent('textDocument/didOpen'),
      'open deferred while not ready');
    CheckEqual(Int64(0), Port.Request('textDocument/hover', '{}'),
      'request refused while not ready');
    CheckTrue(Port.Capabilities = [], 'caps empty while not ready');

    Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
    Fake.SetState(lcsReady);
    { 只轮询响应的消费方也必须触发 deferred didOpen 刷新。 }
    CheckFalse(Port.TryTakeResponse(LId, LPayload),
      'not-ready response poll empty');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'deferred open flushed by response poll');
    CheckTrue(elcHover in Port.Capabilities, 'caps after ready');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'deferred open replayed once');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeResyncAndIdempotence;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  LI, LLastClose, LLastOpen: Integer;
begin
  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    { 同内容重复 DidOpen 幂等：不重复发 didOpen。 }
    Port.DidOpen('same.pas', 'abc', 'pascal');
    Port.DidOpen('same.pas', 'abc', 'pascal');
    CheckEqual(1, Fake.CountSent('textDocument/didOpen'),
      'duplicate open is idempotent');

    { 同路径内容变化：必须先 didClose 再 didOpen（协议不允许重复 open）。 }
    Port.DidOpen('same.pas', 'abcd', 'pascal');
    CheckEqual(1, Fake.CountSent('textDocument/didClose'),
      'changed open closes first');
    CheckEqual(2, Fake.CountSent('textDocument/didOpen'),
      'changed open reopens');
    LLastClose := -1;
    LLastOpen := -1;
    for LI := 0 to Fake.SentCount - 1 do
      if Fake.SentMethodAt(LI) = 'textDocument/didClose' then
        LLastClose := LI
      else if Fake.SentMethodAt(LI) = 'textDocument/didOpen' then
        LLastOpen := LI;
    CheckTrue(LLastClose < LLastOpen, 'close precedes reopen');

    { didChange 精确入队失败：影子推进，恢复后 close+open 全量重放。 }
    Fake.AllowNotify := False;
    Port.DidChange('same.pas', 1, EditorLspChangeMake(4, 0, '!'));
    CheckEqual(0, Fake.CountSent('textDocument/didChange'),
      'full queue rejects change');
    Fake.AllowNotify := True;
    CheckTrue(elcHover in Port.Capabilities, 'refresh after queue recovery');
    CheckEqual(2, Fake.CountSent('textDocument/didClose'),
      'resync closes old doc');
    CheckEqual(3, Fake.CountSent('textDocument/didOpen'), 'resync reopens');
    CheckTrue(Pos('"text":"abcd!"',
      Fake.LastParams('textDocument/didOpen')) > 0,
      'resync carries full shadow text');

    { didSave 入队失败只丢保存动作，不回退文档态/不重开。 }
    Fake.AllowNotify := False;
    Port.DidSave('same.pas');
    Fake.AllowNotify := True;
    CheckTrue(elcHover in Port.Capabilities, 'refresh after save drop');
    CheckEqual(3, Fake.CountSent('textDocument/didOpen'),
      'save drop does not reopen');
    CheckEqual(0, Fake.CountSent('textDocument/didSave'),
      'save drop not sent');

    { didClose 入队失败：保留墓碑，恢复后补发；再开无需额外 close。 }
    Fake.AllowNotify := False;
    Port.DidClose('same.pas');
    Fake.AllowNotify := True;
    CheckTrue(elcHover in Port.Capabilities, 'refresh after close retry');
    CheckEqual(3, Fake.CountSent('textDocument/didClose'),
      'close retried from tombstone');
    Port.DidOpen('same.pas', 'z', 'pascal');
    CheckEqual(4, Fake.CountSent('textDocument/didOpen'),
      'reopen after tombstone');
    CheckEqual(3, Fake.CountSent('textDocument/didClose'),
      'reopen after close needs no second close');
  finally
    Port := nil;
    Fake.Free;
  end;
end;

procedure TestBridge1MiBEditLatency;
const
  kLines = 10000;
  kLineLen = 100;
  kEdits = 500;
  kAttempts = 3;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  Text, LParams: string;
  I, J, A, LLen, LGlobal: Integer;
  SW: TStopwatch;
  Samples: array of Int64;
  Start: Int64;
  BestP50, BestP99: Int64;

  procedure SortSamples;
  var A, B: Integer; T: Int64;
  begin
    for A := 1 to High(Samples) do
    begin
      T := Samples[A]; B := A - 1;
      while (B >= 0) and (Samples[B] > T) do
      begin
        Samples[B + 1] := Samples[B];
        Dec(B);
      end;
      Samples[B + 1] := T;
    end;
  end;

begin
  { 构造 1MiB / 10k 行的确定性文本（O(n) 填充，不走 RTL）。 }
  SetLength(Text, kLines * (kLineLen + 1));
  for I := 0 to kLines - 1 do
  begin
    for J := 1 to kLineLen do
      Text[I * (kLineLen + 1) + J] := 'a';
    Text[I * (kLineLen + 1) + kLineLen + 1] := #10;
  end;
  CheckEqual(Int64(1010000), Int64(Length(Text)), '1MiB fixture size');

  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('big.pas', Text, 'text');
    SetLength(Samples, kEdits);
    BestP50 := High(Int64);
    BestP99 := High(Int64);
    { CI 高负载下单批 p99 可能被 1-2 个调度尖峰抬高；取 3 批最好值，
      仍能抓 O(n)：旧全文 splice/扫描是毫秒级，不是微秒级。 }
    for A := 0 to kAttempts - 1 do
    begin
      for I := 0 to kEdits - 1 do
      begin
        LGlobal := A * kEdits + I;
        { 每行一次插入；之前的插入都在本行之前，偏移补 +LGlobal。 }
        Start := Int64(LGlobal) * (kLineLen + 1) + 50 + LGlobal;
        SW := TStopwatch.StartNew;
        Port.DidChange('big.pas', LGlobal + 1,
          EditorLspChangeMake(Start, 0, 'x'));
        Samples[I] := SW.Elapsed.AsNanoseconds;
      end;
      SortSamples;
      LLen := Samples[kEdits div 2];
      if LLen < BestP50 then
        BestP50 := LLen;
      LLen := Samples[(kEdits * 99) div 100];
      if LLen < BestP99 then
        BestP99 := LLen;
    end;
    CheckTrue(BestP50 <= 100000, '1MiB bridge p50 <= 100us (ns=' +
      IntToStr(BestP50) + ')');
    { 产品门是 p99 <=100us（探针实测 57us）；此腿留 5x 余量只防 O(n)。 }
    CheckTrue(BestP99 <= 500000,
      '1MiB bridge p99 regression guard <= 500us (ns=' +
      IntToStr(BestP99) + ')');

    { 10k 行索引：第 9000 行 col 50；前三批插入都在它之前。 }
    Start := Int64(9000) * (kLineLen + 1) + 50 + kAttempts * kEdits;
    Port.DidChange('big.pas', kAttempts * kEdits + 1,
      EditorLspChangeMake(Start, 0, 'y'));
    LParams := Fake.LastParams('textDocument/didChange');
    CheckTrue(Pos('"start":{"line":9000,"character":50}', LParams) > 0,
      '1MiB bridge line index 9000');
    CheckTrue(Pos('"end":{"line":9000,"character":50}', LParams) > 0,
      '1MiB bridge line index end');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestBridgeRandomizedShadow;
const
  kEdits = 1000;
var
  Fake: TFakeLspClient;
  Port: IEditorLspPort;
  Ref, LNew, LRange, LParams, LIns, LActual: string;
  Boundaries: array of Int64;
  Inserts: array[0..7] of string;
  Seed: Int64;
  I, LStartIdx, LEndIdx, LInsIdx: Integer;
  LStart, LEnd, LVersion: Int64;
  LBefore: Integer;
  LDoc: IJsonDocument;
  LRoot: TJsonValue;

  function NextRand: Int64;
  begin
    Seed := (Seed * 1103515245 + 12345) and $7FFFFFFF;
    Result := Seed;
  end;

  procedure RebuildBoundaries;
  var P, LLen: Integer;
  begin
    LLen := Length(Ref);
    SetLength(Boundaries, 0);
    for P := 0 to LLen do
      if (P = 0) or (P = LLen) or
        ((Ord(Ref[P + 1]) and $C0) <> $80) then
        { 不把编辑点放进 CRLF 中间：否则会造出孤立 \r，而 LSP 服务器
          对孤立 \r 是否换行并无统一口径；编辑器真实操作也不会拆 CRLF。 }
        if not ((P > 0) and (P < LLen) and (Ref[P] = #13) and
          (Ref[P + 1] = #10)) then
        begin
          SetLength(Boundaries, Length(Boundaries) + 1);
          Boundaries[High(Boundaries)] := P;
        end;
  end;

begin
  Ref := 'ab' + #$E4#$B8#$AD + 'c' + #13#10 + 'de' + #10 +
    #$F0#$9F#$98#$80 + 'f' + #10 + 'ghi';
  Inserts[0] := '';
  Inserts[1] := 'x';
  Inserts[2] := 'ab';
  Inserts[3] := #$E4#$B8#$AD;
  Inserts[4] := #$F0#$9F#$98#$80;
  Inserts[5] := #13#10;
  Inserts[6] := 'a' + #10 + 'b';
  Inserts[7] := 'XYZ';
  Seed := 20261106;

  Fake := TFakeLspClient.Create;
  Fake.SetState(lcsReady);
  Fake.SetInit('{"capabilities":{"hoverProvider":true}}');
  Port := LspEditorBridgeCreate(Fake);
  try
    Port.DidOpen('rand.pas', Ref, 'text');
    LVersion := 0;
    for I := 1 to kEdits do
    begin
      RebuildBoundaries;
      LStartIdx := Integer(NextRand mod Length(Boundaries));
      LEndIdx := Integer(NextRand mod Length(Boundaries));
      if LStartIdx > LEndIdx then
      begin
        LInsIdx := LStartIdx;
        LStartIdx := LEndIdx;
        LEndIdx := LInsIdx;
      end;
      LStart := Boundaries[LStartIdx];
      LEnd := Boundaries[LEndIdx];
      LInsIdx := Integer(NextRand mod Length(Inserts));
      LIns := Inserts[LInsIdx];
      LRange := LspRangeJson(Ref, LStart, LEnd);
      CheckTrue(LspApplyByteChange(Ref,
        EditorLspChangeMake(LStart, LEnd - LStart, LIns), LNew) =
        larApplied, 'random reference apply #' + IntToStr(I));
      Inc(LVersion);
      LBefore := Fake.SentCount;
      Port.DidChange('rand.pas', LVersion,
        EditorLspChangeMake(LStart, LEnd - LStart, LIns));
      CheckTrue(Fake.SentCount = LBefore + 1,
        'random didChange sent #' + IntToStr(I));
      LParams := Fake.SentParamsAt(Fake.SentCount - 1);
      CheckTrue(Pos('"range":' + LRange, LParams) > 0,
        'random range #' + IntToStr(I) + ' start=' + IntToStr(LStart) +
        ' end=' + IntToStr(LEnd));
      Ref := LNew;
    end;

    { 代际重启：bridge 必须用影子 buffer 全量重放，内容与参考串一致。 }
    Fake.BumpGeneration;
    CheckTrue(Port.Capabilities <> [], 'random caps after generation bump');
    LParams := Fake.LastParams('textDocument/didOpen');
    LDoc := JsonParse(LParams);
    CheckFalse(LDoc.HasError, 'random replay params parse');
    LRoot := LDoc.Root;
    LActual := ViewStr(LRoot.ObjectGet('textDocument').ObjectGet('text'));
    CheckEqual(Ref, LActual, 'random shadow equals reference after ' +
      IntToStr(kEdits) + ' edits');
    Port := nil;
  finally
    Fake.Free;
  end;
end;

procedure TestInitializeClientCapabilities;
const
  kKeys: array[0..10] of string = (
    'completion', 'hover', 'signatureHelp', 'definition', 'references',
    'rename', 'codeAction', 'formatting', 'documentSymbol',
    'semanticTokens', 'inlayHint');
var
  LParams: string;
  LI: Integer;
begin
  { T6.3 L0：ClientCapabilities 必须完整 asked-for 9 个编辑器特性。
    少声明任一项 → server 不回对应 *Provider → 能力位图恒 false → 菜单全灰。 }
  LParams := LspInitializeParams('file:///work');
  CheckTrue(Pos('"capabilities":{', LParams) > 0,
    'initialize has capabilities object');
  CheckTrue(Pos('"rootUri":"file:///work"', LParams) > 0,
    'initialize rootUri carried');
  for LI := 0 to High(kKeys) do
    CheckTrue(Pos('"' + kKeys[LI] + '":', LParams) > 0,
      'asked-for capability ' + kKeys[LI]);
  { 形状细节：snippetSupport 明确关（本卡不引入 snippet 引擎）、
    hierarchicalDocumentSymbolSupport 开（L7 outline 需要层级）、
    codeActionLiteralSupport 含 organizeImports（L6）。 }
  CheckTrue(Pos('"snippetSupport":false', LParams) > 0,
    'completion snippetSupport false');
  CheckTrue(Pos('"hierarchicalDocumentSymbolSupport":true', LParams) > 0,
    'documentSymbol hierarchical support');
  CheckTrue(Pos('"source.organizeImports"', LParams) > 0,
    'codeAction kind organizeImports declared');
  CheckTrue(Pos('"linkSupport":true', LParams) > 0,
    'definition linkSupport true');
  { T6.4 L0：语义 token legend 与 inlayHint resolveSupport 形状。 }
  CheckTrue(Pos('"tokenTypes":', LParams) > 0,
    'semanticTokens tokenTypes legend declared');
  CheckTrue(Pos('"augmentsSyntaxTokens":true', LParams) > 0,
    'semanticTokens augments syntax tokens');
  CheckTrue(Pos('"resolveSupport":', LParams) > 0,
    'inlayHint resolveSupport declared');
  { 无 rootUri 时仍是合法 null，不写 "null" 字符串。 }
  LParams := LspInitializeParams('');
  CheckTrue(Pos('"rootUri":null', LParams) > 0, 'empty rootUri is null');
end;

procedure TestInitializeCapabilityBitmap;
var
  LInit: string;
  LCaps: TEditorLspCapabilities;
begin
  { server 在 initialize result 声明 9 个 *Provider → 位图 9 位全真。
    这把「客户端 asked-for（上一腿）」与「服务端 advertised → UI 位图」
    接成闭环，缺任一侧都红。 }
  LInit := '{"capabilities":{'
    + '"completionProvider":{"triggerCharacters":["."]},'
    + '"hoverProvider":true,'
    + '"signatureHelpProvider":{"triggerCharacters":["(",","]},'
    + '"definitionProvider":true,'
    + '"referencesProvider":true,'
    + '"renameProvider":{"prepareProvider":true},'
    + '"codeActionProvider":true,'
    + '"documentFormattingProvider":true,'
    + '"documentSymbolProvider":true,'
    + '"semanticTokensProvider":{"full":true},'
    + '"inlayHintProvider":true,'
    + '"diagnosticProvider":{"interFileDependencies":true}}}';
  LCaps := LspCapabilitiesFromInitialize(LInit);
  CheckTrue(elcCompletion in LCaps, 'bitmap completion');
  CheckTrue(elcHover in LCaps, 'bitmap hover');
  CheckTrue(elcSignature in LCaps, 'bitmap signature');
  CheckTrue(elcDefinition in LCaps, 'bitmap definition');
  CheckTrue(elcReferences in LCaps, 'bitmap references');
  CheckTrue(elcRename in LCaps, 'bitmap rename');
  CheckTrue(elcCodeAction in LCaps, 'bitmap codeAction');
  CheckTrue(elcFormat in LCaps, 'bitmap format');
  CheckTrue(elcDiagnostics in LCaps, 'bitmap diagnostics');
  CheckTrue(elcSemanticTokens in LCaps, 'bitmap semanticTokens');
  CheckTrue(elcInlayHints in LCaps, 'bitmap inlayHints');
  CheckEqual(11, Ord(High(TEditorLspCapability)) + 1,
    'capability enum still 11');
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
  T.Test('M2 stop interrupts blocked write', @TestTransportStopInterruptsBlockedWrite);
  T.Test('lsp transport crash stderr (T6.1)', @TestTransportCrashStderr);
  T.Test('lsp transport frame cap (T6.1)', @TestTransportFrameCap);
  T.Test('lsp stderr ring pure (T6.1)', @TestStderrRingPure);
  T.Test('lsp transport bad-json (T6.1)', @TestTransportBadJson);
  T.Test('lsp transport slow (T6.1)', @TestTransportSlow);
  T.Test('lsp transport huge under cap (T6.1)', @TestTransportHugeOk);
  T.Test('lsp transport bad header (T6.1)', @TestTransportBadHeader);
  T.Test('lsp transport zero-budget poll (T6.1)', @TestTransportZeroBudgetPoll);
  T.Test('lsp transport stop bounded (T6.1)', @TestTransportStopBounded);
  T.Test('lsp transport fail-soft (T6.1)', @TestTransportFailSoft);
  T.Test('lsp envelope dispatch (T6.1)', @TestEnvelopeDispatch);
  T.Test('lsp outbound queue policy (T6.1)', @TestOutboundQueuePolicy);
  T.Test('lsp response/notification queues (T6.1)',
    @TestResponseNotificationQueuePolicy);
  T.Test('lsp client handshake/request (T6.1)', @TestClientHandshakeRequest);
  T.Test('lsp client request timeout (T6.1)', @TestClientRequestTimeout);
  T.Test('lsp client cancel (T6.1)', @TestClientCancel);
  T.Test('lsp client stop pending (T6.1)', @TestClientStopPending);
  T.Test('lsp client restart (T6.1)', @TestClientRestart);
  T.Test('lsp client handshake timeout (T6.1)', @TestClientHandshakeTimeout);
  T.Test('lsp client bad frame/server request (T6.1)',
    @TestClientBadFrameAndServerRequest);
  T.Test('lsp client string-id server request (T6.1)',
    @TestClientStringIdServerRequest);
  T.Test('lsp client notification cap (T6.1)', @TestClientNotificationCap);
  T.Test('lsp client real fake server (T6.1)', @TestClientRealFakeServer);
  T.Test('lsp client start/stop cycles (T6.1)', @TestClientStartStopCycles);
  T.Test('lsp utf16 columns/apply (T6.1)', @TestLspUtf16AndApply);
  T.Test('lsp capability/uri parse (T6.1)', @TestLspCapabilitiesParse);
  T.Test('lsp bridge open/change/save/close (T6.1)',
    @TestBridgeOpenChangeSaveClose);
  T.Test('lsp bridge utf16 changes (T6.1)', @TestBridgeUtf16Changes);
  T.Test('lsp bridge multiline change (T6.1)', @TestBridgeMultiLineChange);
  T.Test('lsp bridge lifecycle (T6.1)', @TestBridgeLifecycle);
  T.Test('lsp bridge close while not ready (T6.1)', @TestBridgeCloseWhileNotReady);
  T.Test('lsp bridge restart tombstone (T6.1)',
    @TestBridgeRestartDropsClosedTombstone);
  T.Test('lsp bridge restart replay (T6.1)', @TestBridgeRestartReplay);
  T.Test('lsp bridge responses/filters (T6.1)',
    @TestBridgeResponsesAndFilters);
  T.Test('lsp bridge not-ready deferral (T6.1)', @TestBridgeNotReady);
  T.Test('lsp bridge 1MiB edit latency (T6.1)', @TestBridge1MiBEditLatency);
  T.Test('lsp bridge randomized shadow (T6.1)', @TestBridgeRandomizedShadow);
  T.Test('lsp bridge resync/idempotence (T6.1)',
    @TestBridgeResyncAndIdempotence);
  T.Test('lsp initialize client capabilities (T6.3 L0)',
    @TestInitializeClientCapabilities);
  T.Test('lsp initialize capability bitmap (T6.3 L0)',
    @TestInitializeCapabilityBitmap);
  if not T.Run then
    Halt(1);
end.
