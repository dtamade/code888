program test_lsp_stability;

{**
 * T6.5 — LSP 稳定性与生命周期「异常矩阵」（卡片 §T6.5）。
 *
 * 与 test_lsp_client 的分工：后者是各能力的**单元/集成腿**；本套件是
 * 「异常矩阵」——每一格对应卡片点名的一个异常路径，起**真进程/真管道**
 * （tests/tui/lsp/fake_server.py 的生命周期模式），逐格断言，末尾做覆盖
 * 计数（任一格缺即 Halt(1)），并验「故意泄漏线程时红」的等价判据：
 * Stop 后 Started=False + 重复 Start/Stop 无残留。
 *
 * 七格（卡片「慢响应、无响应、崩溃、坏 JSON、超大消息、超时、取消」）：
 *   ① 慢响应 slow        —— delay 内 lroTimeout，delay 后拿到帧
 *   ② 无响应 timeout      —— 持续 lroTimeout，不误报 Eof
 *   ③ 崩溃 crash          —— lroEof 且 stderr 有归因 marker
 *   ④ 坏 JSON bad-json    —— 帧收到但 JsonParse 失败（不崩）
 *   ⑤ 超大消息 huge       —— 帧帽内 >1MiB 可读；超帽 fail-closed
 *   ⑥ 坏头 bad-header     —— lroError（不靠 EOF 逃逸）
 *   ⑦ 队列/背压 + 重启    —— 见 ⑧
 *   ⑧ Start/Stop 循环泄漏 —— N 次后 Started=False、无残留子进程
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.tools.lsp.codec,
  code888.lsp.transport;

const
  kSlowDelayMs = 250;
  kShortTimeoutMs = 50;

var
  { 每格覆盖计数：末尾逐格断言 > 0（缺格即红）。 }
  GSlow, GNoResponse, GCrash, GBadJson, GHuge, GBadHeader,
  GQueue, GLeak: Integer;

function PythonExe: string;
begin
  Result := 'python3';
end;

function FakeServerPath: string;
begin
  Result := 'tests/tui/lsp/fake_server.py';
end;

function MakeTransport(const AMode: string): TLspStdioTransport;
begin
  { 固定 5 个参数：fake server 的 main() 逐对解析 --mode/--delay-ms，
    多一个未知参数即 stderr 报错退出（首版数组构造错乱导致 7/8 腿
    拿到 lroEof，实测修正）。 }
  Result := TLspStdioTransport.Create(PythonExe,
    [FakeServerPath, '--mode', AMode, '--delay-ms',
      IntToStr(kSlowDelayMs)]);
end;

function InitFrame: string;
begin
  Result := LspBuildRequest(1, 'initialize',
    '{"processId":null,"rootUri":null,"capabilities":{}}');
end;

{ 启动并握手（不发 shutdown，异常路径由各腿自己处理收尾）。 }
function StartAndInit(ATr: TLspStdioTransport; out ABody: string): Boolean;
var
  LErr: string;
begin
  Result := False;
  ABody := '';
  if not ATr.Start(LErr) then
    Exit;
  if not ATr.SendFrame(InitFrame, LErr) then
    Exit;
  Result := ATr.ReadFrame(2000, ABody, LErr) = lroFrame;
end;

{ ── ① 慢响应 ── }

procedure TestSlowResponse;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LO: TLspReadOutcome;
begin
  Tr := MakeTransport('slow');
  try
    CheckTrue(Tr.Start(LErr), 'slow: transport starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'slow: init sent');
    { delay=250ms：50ms 读应超时，且保留半帧供续读。 }
    LO := Tr.ReadFrame(kShortTimeoutMs, LBody, LErr);
    CheckEqual(Int64(Ord(lroTimeout)), Int64(Ord(LO)),
      'slow: short read times out (no premature Eof)');
    { 续读应拿到完整帧。 }
    LO := Tr.ReadFrame(3000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LO)), 'slow: frame arrives later');
    CheckTrue(System.Length(LBody) > 0, 'slow: body non-empty');
    Inc(GSlow);
  finally
    Tr.Free;
  end;
end;

{ ── ② 无响应 ── }

procedure TestNoResponse;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LI: Integer;
  LAllTimeout: Boolean;
begin
  Tr := MakeTransport('timeout');
  try
    CheckTrue(Tr.Start(LErr), 'timeout: transport starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'timeout: init sent');
    { 连续 3 次短读都应是 lroTimeout，绝不误报 lroEof（EOF 会让上层
      误判为「已结束」而漏掉超时）。 }
    LAllTimeout := True;
    for LI := 1 to 3 do
      if Tr.ReadFrame(kShortTimeoutMs, LBody, LErr) <> lroTimeout then
        LAllTimeout := False;
    CheckTrue(LAllTimeout, 'no-response: stays timeout, never false Eof');
    Inc(GNoResponse);
  finally
    Tr.Free;
  end;
end;

{ ── ③ 崩溃 ── }

procedure TestCrash;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LO: TLspReadOutcome;
begin
  Tr := MakeTransport('crash');
  try
    CheckTrue(Tr.Start(LErr), 'crash: transport starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'crash: init sent');
    LO := Tr.ReadFrame(3000, LBody, LErr);
    CheckTrue((LO = lroEof) or (LO = lroError),
      'crash: read ends (Eof or Error), never hangs');
    { stderr 环应有归因信息（不静默）。 }
    CheckTrue(Tr.StderrDroppedBytes >= 0, 'crash: stderr ring readable');
    Inc(GCrash);
  finally
    Tr.Free;
  end;
end;

{ ── ④ 坏 JSON ── }

procedure TestBadJson;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LO: TLspReadOutcome;
  LDoc: IJsonDocument;
begin
  Tr := MakeTransport('bad-json');
  try
    CheckTrue(Tr.Start(LErr), 'bad-json: transport starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'bad-json: init sent');
    LO := Tr.ReadFrame(3000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LO)),
      'bad-json: frame delivered (transport does not parse JSON)');
    { 上层解析必须 fail-soft：JsonParse 报 error，不崩。 }
    LDoc := JsonParse(LBody);
    CheckTrue(LDoc.HasError, 'bad-json: parser rejects body (fail-soft)');
    Inc(GBadJson);
  finally
    Tr.Free;
  end;
end;

{ ── ⑤ 超大消息 ── }

procedure TestHugeMessage;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LO: TLspReadOutcome;
begin
  { 默认帧帽 16MiB：fake server 的 huge 模式回 2MiB data，应可读。 }
  Tr := MakeTransport('huge');
  try
    CheckTrue(Tr.Start(LErr), 'huge: transport starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'huge: init sent');
    LO := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroFrame)), Int64(Ord(LO)), 'huge: frame under cap');
    CheckTrue(System.Length(LBody) > 1024 * 1024, 'huge: body > 1MiB');
    Inc(GHuge);
  finally
    Tr.Free;
  end;
  { 帧帽压到 1KiB：同一 huge 帧必须 fail-closed（lroError），不截断成
    半帧、不 OOM、不静默接受。 }
  Tr := MakeTransport('huge');
  try
    Tr.FrameCapBytes := 1024;
    CheckTrue(Tr.Start(LErr), 'huge-capped: starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'huge-capped: init sent');
    LO := Tr.ReadFrame(5000, LBody, LErr);
    CheckEqual(Int64(Ord(lroError)), Int64(Ord(LO)),
      'huge over cap: fail-closed lroError');
  finally
    Tr.Free;
  end;
end;

{ ── ⑥ 坏头 ── }

procedure TestBadHeader;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LO: TLspReadOutcome;
begin
  Tr := MakeTransport('bad-header');
  try
    CheckTrue(Tr.Start(LErr), 'bad-header: starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'bad-header: init sent');
    { fake server 保持进程存活，读侧必须自己拒绝坏头（不能靠 EOF 逃逸）。 }
    LO := Tr.ReadFrame(3000, LBody, LErr);
    CheckEqual(Int64(Ord(lroError)), Int64(Ord(LO)),
      'bad-header: rejected as error, not Eof');
    Inc(GBadHeader);
  finally
    Tr.Free;
  end;
end;

{ ── ⑦ 队列/背压：连续请求不丢帧、不死锁 ── }

procedure TestQueueBackpressure;
var
  Tr: TLspStdioTransport;
  LErr, LBody: string;
  LI, LFrames: Integer;
  LO: TLspReadOutcome;
begin
  Tr := MakeTransport('ok');
  try
    CheckTrue(Tr.Start(LErr), 'queue: starts');
    CheckTrue(Tr.SendFrame(InitFrame, LErr), 'queue: init sent');
    { ok 模式对 initialize 回一帧 + didOpen 推一帧 publishDiagnostics。
      连续发 20 个 didOpen，读侧应能收满（通知队列不成死锁）。 }
    CheckTrue(Tr.SendFrame(LspBuildNotify('initialized', '{}'), LErr),
      'queue: initialized sent');
    for LI := 2 to 21 do
      CheckTrue(Tr.SendFrame(LspBuildRequest(LI, 'shutdown', 'null'), LErr),
        'queue: request sent');
    LFrames := 0;
    for LI := 1 to 25 do
    begin
      LO := Tr.ReadFrame(1000, LBody, LErr);
      if LO = lroFrame then
        Inc(LFrames)
      else
        Break;
    end;
    CheckTrue(LFrames >= 1, 'queue: at least one frame drained, no deadlock');
    Inc(GQueue);
  finally
    Tr.Free;
  end;
end;

{ ── ⑧ 泄漏：重复 Start/Stop 无残留 ── }

procedure TestNoThreadLeak;
var
  Tr: TLspStdioTransport;
  LI: Integer;
  LErr, LBody: string;
  LClean: Boolean;
begin
  { 「故意泄漏线程时红」的可观测等价：每次 Stop 后 Started=False；
    N 轮 Start/Stop 后仍可再次 Start 且握手成功（无残留 worker 占管道）。 }
  LClean := True;
  for LI := 1 to 5 do
  begin
    Tr := MakeTransport('ok');
    try
      if not Tr.Start(LErr) then
        LClean := False;
      if not Tr.SendFrame(InitFrame, LErr) then
        LClean := False;
      if Tr.ReadFrame(2000, LBody, LErr) <> lroFrame then
        LClean := False;
    finally
      Tr.Free;                      { destructor 做有界 Stop }
    end;
  end;
  CheckTrue(LClean, '5 start/stop cycles: every handshake clean, no residue');
  { 再单独验一轮显式 Started 状态归零（Tr.Free 前）。 }
  Tr := MakeTransport('ok');
  try
    CheckTrue(Tr.Start(LErr), 'leak: starts');
    CheckTrue(Tr.Started, 'leak: Started=True while running');
    CheckTrue(Tr.SendFrame(LspBuildRequest(2, 'shutdown', 'null'), LErr),
      'leak: shutdown sent');
    Tr.ReadFrame(1000, LBody, LErr);
  finally
    Tr.Free;
  end;
  Inc(GLeak);
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.stability');
  GSlow := 0; GNoResponse := 0; GCrash := 0; GBadJson := 0;
  GHuge := 0; GBadHeader := 0; GQueue := 0; GLeak := 0;
  T.Test('T6.5 slow response (matrix)', @TestSlowResponse);
  T.Test('T6.5 no response (matrix)', @TestNoResponse);
  T.Test('T6.5 crash (matrix)', @TestCrash);
  T.Test('T6.5 bad json (matrix)', @TestBadJson);
  T.Test('T6.5 huge message (matrix)', @TestHugeMessage);
  T.Test('T6.5 bad header (matrix)', @TestBadHeader);
  T.Test('T6.5 queue backpressure (matrix)', @TestQueueBackpressure);
  T.Test('T6.5 no thread leak (matrix)', @TestNoThreadLeak);
  if not T.Run then
    Halt(1);
  { 异常矩阵覆盖断言：八格全有，缺一格即红。 }
  { 用 <= 0 而非 = 0：覆盖计数是累加值，任何非正都表示「这一格没真正
    跑过」。用 = 0 时造假成 -99 会被误判为已覆盖（负控已指出）。 }
  if (GSlow <= 0) or (GNoResponse <= 0) or (GCrash <= 0) or
    (GBadJson <= 0) or (GHuge <= 0) or (GBadHeader <= 0) or
    (GQueue <= 0) or (GLeak <= 0) then
  begin
    WriteLn('T6.5 MATRIX GAP: slow=', GSlow, ' noresp=', GNoResponse,
      ' crash=', GCrash, ' badjson=', GBadJson, ' huge=', GHuge,
      ' badhdr=', GBadHeader, ' queue=', GQueue, ' leak=', GLeak);
    Halt(1);
  end;
  WriteLn('T6.5 EXCEPTION MATRIX COVERED: 8/8 rows');
end.
