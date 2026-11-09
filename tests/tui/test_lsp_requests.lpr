program test_lsp_requests;

{**
 * T6.3 L1 — editor.lsp.requests 纯模型门测（零 IO / 零线程 / 零进程）。
 *
 * 覆盖（规划 §3 L1）：
 *   ① 能力门：位图 8 位精确映射、documentSymbol 不伪造、显式 Enable/Disable
 *      叠加、能力消失撤 pending；
 *   ② gen/id：Request 返回 id、槽记录 gen/pos/version、method 单源；
 *   ③ 同 kind 覆盖：Cancel 旧 id + gen 递增、旧响应按 unknown 丢弃；
 *   ④ 陈旧 / pos / version 丢弃：AValidateStale 二次校验；未知 id fail-soft；
 *   ⑤ 错误即结果：顶层 error(对象)/code/message、超时 -32001 / 取消 -32800；
 *   ⑥ 有界泵：每帧上限、剩余留下拍、'null'/'[]' 合法结果不误判畸形；
 *   ⑦ 畸形 fail-soft：空串 / 坏 JSON / error 形状不全 / 业务对象带 error 字段；
 *   ⑧ Cancel / CancelAll / 关闭换文件：清槽、gen 单调、无半激活浮层。
 *
 * 失败即 Halt(1)。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp,
  code888.tui.editor.lsp.requests;

const
  kUri = 'file:///w/a.pas';

type
  TResp = record
    Id: Int64;
    Payload: string;
  end;

  { 假窄口：普通类 + 手工引用计数（与 test_lsp_session 的 TFakePort 同形，
    测试自己 Free，避免接口/对象双释放）。可直驱的响应队列 + 请求/cancel 记录。 }
  TFakePort = class(TObject, IEditorLspPort)
  private
    FRefCount: Integer;
    FResps: array of TResp;
    FHead: Integer;
  protected
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
    function QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
  public
    Caps: TEditorLspCapabilities;
    LastMethod, LastParams: string;
    NextId: Int64;
    NRequest, NCancel: Integer;
    LastCancelled: Int64;
    constructor Create;
    procedure DidOpen(const APath, AText, ALangId: string);
    procedure DidChange(const APath: string; AVersion: Int64;
      const AChange: TEditorLspChange);
    procedure DidSave(const APath: string);
    procedure DidClose(const APath: string);
    function Request(const AMethod, AParamsJson: string): Int64;
    procedure Cancel(ARequestId: Int64);
    function TryTakeResponse(out ARequestId: Int64;
      out APayloadJson: string): Boolean;
    function TryTakeNotification(out AMethod, APayloadJson: string): Boolean;
    function Capabilities: TEditorLspCapabilities;
    procedure Enqueue(AId: Int64; const APayload: string);
    function Pending: Integer;
  end;

function TFakePort._AddRef: LongInt; cdecl;
begin
  Inc(FRefCount);
  Result := FRefCount;
end;

function TFakePort._Release: LongInt; cdecl;
begin
  Dec(FRefCount);
  Result := FRefCount;
end;

function TFakePort.QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
begin
  if GetInterface(IID, Obj) then
    Result := 0
  else
    Result := -1;
end;

constructor TFakePort.Create;
begin
  inherited Create;
  FRefCount := 0;
  FHead := 0;
  Caps := [];
  NextId := 100;
  NRequest := 0;
  NCancel := 0;
  LastCancelled := 0;
  LastMethod := '';
  LastParams := '';
end;

procedure TFakePort.DidOpen(const APath, AText, ALangId: string);
begin
end;

procedure TFakePort.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
begin
end;

procedure TFakePort.DidSave(const APath: string);
begin
end;

procedure TFakePort.DidClose(const APath: string);
begin
end;

function TFakePort.Request(const AMethod, AParamsJson: string): Int64;
begin
  Inc(NRequest);
  LastMethod := AMethod;
  LastParams := AParamsJson;
  Result := NextId;
  Inc(NextId);
end;

procedure TFakePort.Cancel(ARequestId: Int64);
begin
  Inc(NCancel);
  LastCancelled := ARequestId;
end;

function TFakePort.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
begin
  ARequestId := 0;
  APayloadJson := '';
  if FHead >= System.Length(FResps) then
    Exit(False);
  ARequestId := FResps[FHead].Id;
  APayloadJson := FResps[FHead].Payload;
  Inc(FHead);
  Result := True;
end;

function TFakePort.TryTakeNotification(out AMethod,
  APayloadJson: string): Boolean;
begin
  AMethod := '';
  APayloadJson := '';
  Result := False;
end;

function TFakePort.Capabilities: TEditorLspCapabilities;
begin
  Result := Caps;
end;

procedure TFakePort.Enqueue(AId: Int64; const APayload: string);
var
  LN: Integer;
begin
  LN := System.Length(FResps);
  SetLength(FResps, LN + 1);
  FResps[LN].Id := AId;
  FResps[LN].Payload := APayload;
end;

function TFakePort.Pending: Integer;
begin
  Result := System.Length(FResps) - FHead;
end;

{ ── 辅助 ── }

function AllCaps: TEditorLspCapabilities;
begin
  Result := [elcCompletion, elcHover, elcSignature, elcDefinition,
    elcReferences, elcRename, elcCodeAction, elcFormat, elcSemanticTokens,
    elcInlayHints, elcDiagnostics];
end;

function ErrPayload(ACode: Integer; const AMsg: string): string;
begin
  Result := '{"error":{"code":' + IntToStr(ACode) + ',"message":"' +
    AMsg + '"}}';
end;

procedure Build(var APort: TFakePort; var AReq: TEditorLspRequests);
begin
  APort := TFakePort.Create;
  AReq := TEditorLspRequests.Create(APort as IEditorLspPort);
end;

procedure FreeAll(var APort: TFakePort; var AReq: TEditorLspRequests);
begin
  AReq.Free;
  APort.Free;
end;

{ ── ① 能力门 ── }

procedure TestCapabilityGate;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId: Int64;
  LRes: TEditorLspResultArray;
  LF: TEditorLspFeature;
  LN: Integer;
begin
  Build(Port, R);
  try
    { 空位图：8 位派生全关，documentSymbol 也不伪造。 }
    R.SetCapabilities([]);
    CheckTrue(R.Gate = [], 'empty gate is empty set');
    CheckFalse(R.IsEnabled(elfCompletion), 'gate completion off');
    CheckFalse(R.IsEnabled(elfDocumentSymbol), 'gate documentSymbol not faked');
    LId := R.Request(elfHover, '{}', 1, 1);
    CheckEqual(Int64(0), LId, 'gated request returns 0');
    CheckEqual(0, Port.NRequest, 'gated request not sent');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfHover))),
      'gated slot stays idle');

    { 满位图：T6.3 的 8 位 + T6.4 的 2 位（semanticTokens/inlayHint）
      = 10 位精确映射；documentSymbol 仍关（位图无位）。 }
    R.SetCapabilities(AllCaps);
    CheckTrue(R.IsEnabled(elfCompletion), 'gate completion on');
    CheckTrue(R.IsEnabled(elfHover), 'gate hover on');
    CheckTrue(R.IsEnabled(elfSignature), 'gate signature on');
    CheckTrue(R.IsEnabled(elfDefinition), 'gate definition on');
    CheckTrue(R.IsEnabled(elfReferences), 'gate references on');
    CheckTrue(R.IsEnabled(elfRename), 'gate rename on');
    CheckTrue(R.IsEnabled(elfCodeAction), 'gate codeAction on');
    CheckTrue(R.IsEnabled(elfFormat), 'gate format on');
    CheckTrue(R.IsEnabled(elfSemanticTokens), 'gate semanticTokens on (T6.4)');
    CheckTrue(R.IsEnabled(elfInlayHint), 'gate inlayHint on (T6.4)');
    CheckFalse(R.IsEnabled(elfDocumentSymbol), 'gate docSymbol stays off');
    LN := 0;
    for LF := Low(TEditorLspFeature) to High(TEditorLspFeature) do
      if LF in R.Gate then
        Inc(LN);
    CheckEqual(10, LN, 'bitmap maps exactly 10 features (T6.3 8 + T6.4 2)');

    { 显式使能补位图未覆盖项；Disable 覆盖位图派生位。 }
    R.EnableFeature(elfDocumentSymbol);
    CheckTrue(R.IsEnabled(elfDocumentSymbol), 'explicit enable docSymbol');
    R.DisableFeature(elfHover);
    CheckFalse(R.IsEnabled(elfHover), 'explicit disable overrides bitmap');
    LId := R.Request(elfHover, '{}', 1, 1);
    CheckEqual(Int64(0), LId, 'disabled request returns 0');
    CheckEqual(0, Port.NRequest, 'disabled request not sent');

    { 能力消失（重启 / 重协商）：撤 pending，不留半激活请求。用纯位图
      派生的 completion（不叠加显式 enable），SetCapabilities([]) 后 gate
      即不含它。 }
    LId := R.Request(elfCompletion, '{}', 1, 1);
    CheckTrue(LId > 0, 'completion pending before caps drop');
    CheckEqual(Int64(elsWaiting), Int64(Ord(R.SlotState(elfCompletion))),
      'completion waiting');
    R.SetCapabilities([]);
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfCompletion))),
      'caps drop clears pending');
    CheckEqual(1, Port.NCancel, 'caps drop cancels pending');
    CheckEqual(LId, Port.LastCancelled, 'cancelled exact id');
    { 迟到的旧响应按 unknown 丢弃（gen 单调，槽已清）。 }
    Port.Enqueue(LId, '{"contents":"late"}');
    CheckEqual(0, R.Poll(1, 1, True, LRes), 'late response dropped');
    CheckEqual(Int64(1), R.Stats.UnknownDropped, 'unknown dropped counted');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ② gen / id / method 单源 ── }

procedure TestGenAndMethod;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId: Int64;
begin
  Build(Port, R);
  try
    R.SetCapabilities(AllCaps);
    LId := R.Request(elfCompletion,
      '{"textDocument":{"uri":"' + kUri + '"}}', 42, 7);
    CheckEqual(Int64(100), LId, 'request returns port id');
    CheckEqual(1, Port.NRequest, 'one request sent');
    CheckEqual('textDocument/completion', Port.LastMethod, 'method single source');
    CheckTrue(Pos(kUri, Port.LastParams) > 0, 'params passed through');
    CheckEqual(LId, R.PendingId(elfCompletion), 'slot holds id');
    CheckEqual(Int64(elsWaiting), Int64(Ord(R.SlotState(elfCompletion))),
      'slot waiting');
    CheckEqual(Int64(1), R.Generation, 'gen advanced once');
    CheckEqual(1, R.Stats.RequestsSent, 'requests sent counted');
    CheckEqual(1, R.Stats.Pending, 'pending count 1');

    { method 单源逐特性（9 个，不重复散落字面量）。 }
    R.CancelAll;
    CheckEqual('textDocument/hover',
      EditorLspFeatureMethod(elfHover), 'hover method');
    CheckEqual('textDocument/signatureHelp',
      EditorLspFeatureMethod(elfSignature), 'signature method');
    CheckEqual('textDocument/definition',
      EditorLspFeatureMethod(elfDefinition), 'definition method');
    CheckEqual('textDocument/references',
      EditorLspFeatureMethod(elfReferences), 'references method');
    CheckEqual('textDocument/rename',
      EditorLspFeatureMethod(elfRename), 'rename method');
    CheckEqual('textDocument/codeAction',
      EditorLspFeatureMethod(elfCodeAction), 'codeAction method');
    CheckEqual('textDocument/formatting',
      EditorLspFeatureMethod(elfFormat), 'format method');
    CheckEqual('textDocument/documentSymbol',
      EditorLspFeatureMethod(elfDocumentSymbol), 'documentSymbol method');
    CheckEqual('completion',
      EditorLspFeatureName(elfCompletion), 'feature name');
    { CancelAll 后 gen 仍单调（不回退），槽全清。 }
    CheckEqual(Int64(1), R.Generation, 'gen monotonic after cancelall');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfCompletion))),
      'cancelall clears slot');
    CheckEqual(0, R.Stats.Pending, 'pending zero after cancelall');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ③ 同 kind 覆盖 ── }

procedure TestSameKindOverwrite;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId1, LId2: Int64;
  LRes: TEditorLspResultArray;
begin
  Build(Port, R);
  try
    R.SetCapabilities(AllCaps);
    LId1 := R.Request(elfCompletion, '{"prefix":"a"}', 1, 1);
    LId2 := R.Request(elfCompletion, '{"prefix":"ab"}', 2, 1);
    CheckEqual(Int64(101), LId2, 'second id increased');
    CheckEqual(LId2, R.PendingId(elfCompletion), 'slot holds newest id');
    CheckEqual(Int64(2), R.Generation, 'gen advanced twice');
    CheckEqual(1, Port.NCancel, 'old request cancelled');
    CheckEqual(LId1, Port.LastCancelled, 'cancelled exact old id');
    CheckEqual(1, R.Stats.Pending, 'still one pending slot');

    { 旧响应（含 client 为被取消 id 合成的 -32800）→ unknown 丢弃。 }
    Port.Enqueue(LId1, ErrPayload(-32800, 'cancelled'));
    CheckEqual(0, R.Poll(2, 1, True, LRes), 'superseded old response dropped');
    CheckEqual(Int64(1), R.Stats.UnknownDropped, 'unknown counted');
    CheckEqual(LId2, R.PendingId(elfCompletion), 'newest slot intact');

    { 新响应正常产出，gen/pos/version 精确。 }
    Port.Enqueue(LId2, '{"items":[]}');
    CheckEqual(1, R.Poll(2, 1, True, LRes), 'newest response produced');
    CheckEqual(Int64(LId2), LRes[0].RequestId, 'result id');
    CheckEqual(Int64(2), LRes[0].Gen, 'result gen');
    CheckEqual(Int64(2), LRes[0].Pos, 'result pos');
    CheckEqual(Int64(1), LRes[0].DocVersion, 'result version');
    CheckEqual(Int64(Ord(eloSuccess)), Int64(Ord(LRes[0].Outcome)),
      'result success');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfCompletion))),
      'slot cleared after result');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ④ 陈旧 / pos / version 丢弃 ── }

procedure TestStaleDrop;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId: Int64;
  LRes: TEditorLspResultArray;
begin
  Build(Port, R);
  try
    R.SetCapabilities(AllCaps);
    { 打字：pos 变化 → 丢弃。 }
    LId := R.Request(elfCompletion, '{}', 5, 1);
    Port.Enqueue(LId, '{"items":[{"label":"a"}]}');
    CheckEqual(0, R.Poll(6, 1, True, LRes), 'pos mismatch dropped');
    CheckEqual(Int64(1), R.Stats.StaleDropped, 'stale counted');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfCompletion))),
      'stale clears slot');

    { 文档版本变化 → 丢弃。 }
    LId := R.Request(elfHover, '{}', 5, 1);
    Port.Enqueue(LId, '{"contents":"old"}');
    CheckEqual(0, R.Poll(5, 2, True, LRes), 'version mismatch dropped');
    CheckEqual(Int64(2), R.Stats.StaleDropped, 'stale counted again');

    { 显式动作类（AValidateStale=False）：pos/version 变了仍按 id/gen 消费
      （跳转 / 重命名是用户主动动作，结果应回到发起时的位置）。 }
    LId := R.Request(elfDefinition, '{}', 5, 1);
    Port.Enqueue(LId, '{"uri":"file:///w/b.pas","range":{}}');
    CheckEqual(1, R.Poll(999, 999, False, LRes), 'explicit action not stale-dropped');
    CheckEqual(Int64(LId), LRes[0].RequestId, 'explicit result id');

    { 未知 id → fail-soft 丢弃，不影响其它槽。 }
    Port.Enqueue(999999, '{"junk":true}');
    CheckEqual(0, R.Poll(5, 1, True, LRes), 'unknown id dropped');
    CheckEqual(Int64(1), R.Stats.UnknownDropped, 'unknown counted');

    { 恰好匹配 → 消费。 }
    LId := R.Request(elfSignature, '{}', 9, 3);
    Port.Enqueue(LId, '{"signatures":[]}');
    CheckEqual(1, R.Poll(9, 3, True, LRes), 'exact match consumed');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ⑤ 错误即结果 ── }

procedure TestErrorAsResult;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId: Int64;
  LRes: TEditorLspResultArray;
begin
  Build(Port, R);
  try
    R.SetCapabilities(AllCaps);
    CheckFalse(R.HasLastError, 'no last error initially');

    { bridge 形状：顶层 error 对象 + code + message。 }
    LId := R.Request(elfHover, '{}', 1, 1);
    Port.Enqueue(LId, ErrPayload(-32601, 'method not found'));
    CheckEqual(1, R.Poll(1, 1, True, LRes), 'error produced as result');
    CheckEqual(Int64(Ord(eloError)), Int64(Ord(LRes[0].Outcome)),
      'outcome error');
    CheckEqual(Int64(-32601), Int64(LRes[0].ErrorCode), 'error code kept');
    CheckEqual('method not found', LRes[0].ErrorMessage, 'error message kept');
    CheckEqual(1, R.Stats.ErrorsConsumed, 'errors consumed counted');
    CheckTrue(R.HasLastError, 'last error set');
    CheckEqual(Int64(-32601), Int64(R.LastErrorCode), 'last error code');
    CheckEqual('method not found', R.LastErrorMessage, 'last error message');
    CheckEqual(Int64(Ord(elfHover)), Int64(Ord(R.LastErrorFeature)),
      'last error feature');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfHover))),
      'error clears slot');

    { 超时 -32001 / 取消 -32800 / 退出 -32002 按错误消费、不重试、不阻塞。 }
    LId := R.Request(elfCompletion, '{}', 1, 1);
    Port.Enqueue(LId, ErrPayload(-32001, 'timeout'));
    CheckEqual(1, R.Poll(1, 1, True, LRes), 'timeout produced');
    CheckEqual(Int64(-32001), Int64(R.LastErrorCode), 'timeout code');
    LId := R.Request(elfCompletion, '{}', 1, 1);
    Port.Enqueue(LId, ErrPayload(-32800, 'cancelled'));
    CheckEqual(1, R.Poll(1, 1, True, LRes), 'cancel produced');
    CheckEqual(Int64(-32800), Int64(R.LastErrorCode), 'cancel code');
    LId := R.Request(elfCompletion, '{}', 1, 1);
    Port.Enqueue(LId, ErrPayload(-32002, 'server exited'));
    CheckEqual(1, R.Poll(1, 1, True, LRes), 'exit produced');
    CheckEqual(4, R.Stats.ErrorsConsumed, 'four errors consumed total');
    CheckEqual(0, R.Stats.Pending, 'no pending left');
    CheckEqual(0, Port.NCancel, 'errors do not cancel');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ⑥ 有界泵 ── }

procedure TestBoundedPump;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LI: Integer;
  LIds: array of Int64;
  LId1, LId2, LId3: Int64;
  LRes: TEditorLspResultArray;
begin
  { 小上限 3，便于断言；真实默认 64 由常量门测钉住。 }
  Port := TFakePort.Create;
  R := TEditorLspRequests.Create(Port as IEditorLspPort, 3);
  try
    R.SetCapabilities(AllCaps);
    CheckEqual(Int64(64), Int64(kEditorLspRequestsMaxPerTick),
      'default tick bound 64');
    { 先发 5 个不同特性的请求，收集真实 id，再按 id enqueue 5 条响应。 }
    SetLength(LIds, 5);
    for LI := 0 to 4 do
    begin
      LIds[LI] := R.Request(TEditorLspFeature(LI), '{}', 1, 1);
      CheckTrue(LIds[LI] > 0, 'bounded request sent');
    end;
    for LI := 0 to 4 do
      Port.Enqueue(LIds[LI], '{"ok":' + IntToStr(LI) + '}');
    CheckEqual(5, R.Stats.Pending, 'five pending slots');
    { 每拍最多 3 条：第一拍 3 条结果，第二拍 2 条。 }
    CheckEqual(3, R.Poll(1, 1, True, LRes), 'first tick capped at 3');
    CheckEqual(2, R.Stats.Pending, 'two slots remaining');
    CheckEqual(2, Port.Pending, 'first tick drained 3 of 5 responses');
    CheckEqual(2, R.Poll(1, 1, True, LRes), 'second tick drains rest');
    CheckEqual(0, R.Stats.Pending, 'all slots cleared');
    CheckEqual(5, R.Stats.ResultsProduced, 'five results produced');
    { 'null' / '[]' / 标量都是合法结果，不误判畸形。 }
    LId1 := R.Request(elfHover, '{}', 1, 1);
    LId2 := R.Request(elfSignature, '{}', 1, 1);
    LId3 := R.Request(elfDefinition, '{}', 1, 1);
    Port.Enqueue(LId1, 'null');
    Port.Enqueue(LId2, '[]');
    Port.Enqueue(LId3, '42');
    CheckEqual(3, R.Poll(1, 1, True, LRes), 'wellformed null/array/scalar');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ⑦ 畸形 fail-soft ── }

procedure TestMalformedFailSoft;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId: Int64;
  LRes: TEditorLspResultArray;
  LCode: Integer;
  LMsg: string;
begin
  { 纯函数：错误形状识别严格（防把成功结果里带 error 字段的业务对象误判）。 }
  CheckTrue(EditorLspParseError(ErrPayload(-32001, 'timeout'), LCode, LMsg),
    'wellformed error detected');
  CheckEqual(Int64(-32001), Int64(LCode), 'parsed error code');
  CheckEqual('timeout', LMsg, 'parsed error message');
  CheckFalse(EditorLspParseError('{"contents":{"error":"business"}}',
    LCode, LMsg), 'nested business error not misread');
  CheckFalse(EditorLspParseError('{"error":"string"}', LCode, LMsg),
    'error must be object');
  CheckFalse(EditorLspParseError('{"error":{"code":-1}}', LCode, LMsg),
    'error needs message');
  CheckFalse(EditorLspParseError('{"error":{"message":"x"}}', LCode, LMsg),
    'error needs code');
  CheckFalse(EditorLspParseError('{bad json', LCode, LMsg), 'bad json error');
  { 审计 L1#19：JSON-RPC error.code 标准是小整数，但非标 server 可发
    Int64 大值；旧 Integer(AsInt) 让 2^32→0 伪装成「无错误码」。
    诊断字段应饱和钳到 Integer 界，不静默归零。 }
  CheckTrue(EditorLspParseError(
    '{"error":{"code":4294967296,"message":"huge"}}', LCode, LMsg),
    'huge error code parsed');
  CheckEqual(Int64(MaxInt), Int64(LCode), 'huge error code saturated');
  CheckEqual('huge', LMsg, 'huge error message kept');
  CheckTrue(EditorLspParseError(
    '{"error":{"code":2147483648,"message":"wrap"}}', LCode, LMsg),
    'int32 wrap error code parsed');
  CheckEqual(Int64(MaxInt), Int64(LCode), 'wrapped error code saturated');
  CheckTrue(EditorLspPayloadWellFormed('null'), 'null wellformed');
  CheckTrue(EditorLspPayloadWellFormed('[]'), 'array wellformed');
  CheckTrue(EditorLspPayloadWellFormed('{"a":1}'), 'object wellformed');
  CheckFalse(EditorLspPayloadWellFormed(''), 'empty not wellformed');
  CheckFalse(EditorLspPayloadWellFormed('{oops'), 'bad json not wellformed');

  Build(Port, R);
  try
    R.SetCapabilities(AllCaps);
    { 空串 / 坏 JSON → 畸形丢弃，不产出、不崩、清槽。 }
    LId := R.Request(elfHover, '{}', 1, 1);
    Port.Enqueue(LId, '');
    CheckEqual(0, R.Poll(1, 1, True, LRes), 'empty payload dropped');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfHover))),
      'empty clears slot');

    LId := R.Request(elfHover, '{}', 1, 1);
    Port.Enqueue(LId, '{not json');
    CheckEqual(0, R.Poll(1, 1, True, LRes), 'bad json dropped');
    CheckEqual(2, R.Stats.MalformedDropped, 'malformed counted twice');
    CheckEqual(0, R.Stats.ResultsProduced, 'no results from malformed');
    CheckEqual(0, R.Stats.Pending, 'no pending left');

    { 单次分类的边界：成功结果里嵌套 error 字段、error 形状不全，都不得
      被误判为 eloError / 畸形（防回潮成「见 error 键即错误」）。 }
    LId := R.Request(elfHover, '{}', 1, 1);
    Port.Enqueue(LId, '{"contents":{"error":"business data"}}');
    CheckEqual(1, R.Poll(1, 1, True, LRes), 'nested error field is success');
    CheckEqual(Int64(Ord(eloSuccess)), Int64(Ord(LRes[0].Outcome)),
      'nested error not misread');
    LId := R.Request(elfHover, '{}', 1, 1);
    Port.Enqueue(LId, '{"error":{"code":-1}}');
    CheckEqual(1, R.Poll(1, 1, True, LRes), 'incomplete error is success');
    CheckEqual(Int64(Ord(eloSuccess)), Int64(Ord(LRes[0].Outcome)),
      'incomplete error not misread');
  finally
    FreeAll(Port, R);
  end;
end;

{ ── ⑧ Cancel / CancelAll / 关闭换文件 ── }

procedure TestCancelAndClose;
var
  Port: TFakePort;
  R: TEditorLspRequests;
  LId: Int64;
  LRes: TEditorLspResultArray;
begin
  Build(Port, R);
  try
    R.SetCapabilities(AllCaps);
    LId := R.Request(elfHover, '{}', 1, 1);
    R.Cancel(elfHover);
    CheckEqual(1, Port.NCancel, 'cancel sent once');
    CheckEqual(LId, Port.LastCancelled, 'cancel exact id');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfHover))),
      'cancel clears slot');
    R.Cancel(elfHover);
    CheckEqual(1, Port.NCancel, 'cancel idempotent (no double cancel)');
    { 迟到响应按 unknown 丢弃，gen 单调不回退。 }
    Port.Enqueue(LId, '{"contents":"late"}');
    CheckEqual(0, R.Poll(1, 1, True, LRes), 'late after cancel dropped');
    CheckEqual(Int64(1), R.Stats.UnknownDropped, 'late unknown counted');

    { 换文件 / 禁用：CancelAll 清全部槽，且 gen 单调。 }
    R.Request(elfHover, '{}', 1, 1);
    R.Request(elfCompletion, '{}', 1, 1);
    R.EnableFeature(elfDocumentSymbol);
    R.Request(elfDocumentSymbol, '{}', 1, 1);
    CheckEqual(3, R.Stats.Pending, 'three pending before close');
    R.CancelAll;
    CheckEqual(0, R.Stats.Pending, 'cancelall clears all');
    CheckEqual(Int64(elsIdle), Int64(Ord(R.SlotState(elfDocumentSymbol))),
      'cancelall clears docSymbol slot');
    CheckEqual(Int64(4), R.Generation, 'gen monotonic through close');
    { CancelAll 后再 Request 仍可正常工作（无半激活状态）。 }
    LId := R.Request(elfHover, '{}', 2, 2);
    CheckTrue(LId > 0, 'works after close');
    CheckEqual(Int64(5), R.Generation, 'gen advances after close');
    Port.Enqueue(LId, '{"contents":"fresh"}');
    CheckEqual(1, R.Poll(2, 2, True, LRes), 'fresh response produced');
  finally
    FreeAll(Port, R);
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.editor.lsp.requests');
  T.Test('lsp requests capability gate (T6.3 L1)', @TestCapabilityGate);
  T.Test('lsp requests gen/id/method (T6.3 L1)', @TestGenAndMethod);
  T.Test('lsp requests same-kind overwrite (T6.3 L1)', @TestSameKindOverwrite);
  T.Test('lsp requests stale/pos/version drop (T6.3 L1)', @TestStaleDrop);
  T.Test('lsp requests error-as-result (T6.3 L1)', @TestErrorAsResult);
  T.Test('lsp requests bounded pump (T6.3 L1)', @TestBoundedPump);
  T.Test('lsp requests malformed fail-soft (T6.3 L1)', @TestMalformedFailSoft);
  T.Test('lsp requests cancel/close (T6.3 L1)', @TestCancelAndClose);
  if not T.Run then
    Halt(1);
end.
