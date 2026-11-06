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
  nextpas.core.platform.env,
  nextpas.core.sync,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tools.lsp.codec,
  code888.lsp.transport,
  code888.lsp.client,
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
  LMethod, LParams, LResult, LError: string;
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
  T.Test('lsp client notification cap (T6.1)', @TestClientNotificationCap);
  T.Test('lsp client real fake server (T6.1)', @TestClientRealFakeServer);
  T.Test('lsp client start/stop cycles (T6.1)', @TestClientStartStopCycles);
  if not T.Run then
    Halt(1);
end.
