program test_lsp_session;

{ T6.2 L4a — 编辑器 LSP 会话编排纯模型门测：
  ① 默认 off 零开销；Enabled 开关的收尾语义；
  ② 扩展名决议：命中/大小写/未命中/disabled/空命令/无扩展名；
  ③ 文档生命周期 DidOpen/DidChange(版本+Gen 去重)/DidSave/DidClose/重开；
  ④ 有界通知泵：publish 分流（当前 URI 走 handler / 异 URI 走 store）、
     非 publish/畸形/缺 uri 不误投、每帧上限节流不丢条、多 URI 独立、
     Close 只清当前组；
  ⑤ 共享 store 与观测计数。
  失败即 Halt(1)。零 IO/线程/进程。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.tui.editor.lsp,
  code888.tui.editor.diagnostics,
  code888.tui.lsp.bridge,
  code888.tui.session.lsp;

const
  kPathA = '/w/a.pas';
  kPathB = '/w/b.PAS';
  kUriA = 'file:///w/a.pas';
  kUriB = 'file:///w/b.PAS';
  kUriOther = 'file:///w/c.pas';

type
  TNote = record
    Method, Params: string;
  end;

  { 可直驱的假窄口：普通类 + 手工引用计数（禁用自动释放，测试自己
    Free；与 test_lsp_client 的 TFakeLspClient 同形，避免接口/对象双释放）。 }
  TFakePort = class(TObject, IEditorLspPort)
  private
    FRefCount: Integer;
    FNotes: array of TNote;
    FNoteHead: Integer;
  protected
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
    function QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
  public
    OpenPath, OpenText, OpenLang: string;
    ChangePath: string;
    ChangeVersion: Int64;
    ChangeData: TEditorLspChange;
    SavePath, ClosePath: string;
    NOpen, NChange, NSave, NClose: Integer;
    procedure DidOpen(const APath, AText, ALangId: string);
    procedure DidChange(const APath: string; AVersion: Int64;
      const AChange: TEditorLspChange);
    procedure DidSave(const APath: string);
    procedure DidClose(const APath: string);
    function Request(const AMethod, AParamsJson: string): Int64;
    procedure Cancel(ARequestId: Int64);
    function TryTakeResponse(out ARequestId: Int64;
      out APayloadJson: string): Boolean;
    function TryTakeNotification(out AMethod, AParamsJson: string): Boolean;
    function Capabilities: TEditorLspCapabilities;
    procedure Enqueue(const AMethod, AParamsJson: string);
    function Pending: Integer;
  end;

  { 当前 URI handler：记录被叫次数，并用给定 resolver 精确入库（模拟页控）。 }
  TPublishProbe = class
  public
    Store: TEditorDiagnosticStore;
    Calls: Integer;
    function Handle(const AParamsJson: string): Boolean;
    function ResolveByte(ALine, ACharacter: Integer): Int64;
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
  { 不自动 Free：测试显式释放，session 借用接口不影响对象生命周期。 }
end;

function TFakePort.QueryInterface(constref IID: TGUID; out Obj): LongInt; cdecl;
begin
  if GetInterface(IID, Obj) then
    Result := 0
  else
    Result := -1;
end;

procedure TFakePort.DidOpen(const APath, AText, ALangId: string);
begin
  Inc(NOpen);
  OpenPath := APath;
  OpenText := AText;
  OpenLang := ALangId;
end;

procedure TFakePort.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
begin
  Inc(NChange);
  ChangePath := APath;
  ChangeVersion := AVersion;
  ChangeData := AChange;
end;

procedure TFakePort.DidSave(const APath: string);
begin
  Inc(NSave);
  SavePath := APath;
end;

procedure TFakePort.DidClose(const APath: string);
begin
  Inc(NClose);
  ClosePath := APath;
end;

function TFakePort.Request(const AMethod, AParamsJson: string): Int64;
begin
  Result := 0;
end;

procedure TFakePort.Cancel(ARequestId: Int64);
begin
end;

function TFakePort.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
begin
  ARequestId := 0;
  APayloadJson := '';
  Result := False;
end;

function TFakePort.TryTakeNotification(out AMethod,
  AParamsJson: string): Boolean;
begin
  AMethod := '';
  AParamsJson := '';
  if FNoteHead >= System.Length(FNotes) then
    Exit(False);
  AMethod := FNotes[FNoteHead].Method;
  AParamsJson := FNotes[FNoteHead].Params;
  Inc(FNoteHead);
  Result := True;
end;

function TFakePort.Capabilities: TEditorLspCapabilities;
begin
  Result := [];
end;

procedure TFakePort.Enqueue(const AMethod, AParamsJson: string);
var
  LN: Integer;
begin
  LN := System.Length(FNotes);
  SetLength(FNotes, LN + 1);
  FNotes[LN].Method := AMethod;
  FNotes[LN].Params := AParamsJson;
end;

function TFakePort.Pending: Integer;
begin
  Result := System.Length(FNotes) - FNoteHead;
end;

function TPublishProbe.ResolveByte(ALine, ACharacter: Integer): Int64;
begin
  { 页控真实行表：每行 10 字节，列按 UTF-16 直取。 }
  Result := Int64(ALine) * 10 + ACharacter;
end;

function TPublishProbe.Handle(const AParamsJson: string): Boolean;
begin
  Inc(Calls);
  Result := Store.ApplyPublishEx(AParamsJson, '', @ResolveByte);
end;

{ ── 辅助 ── }

function SpecsStandard: TLspServerSpecArray;
begin
  SetLength(Result, 2);
  Result[0] := LspServerSpecMake('.pas', 'pasls', 'pascal', False);
  Result[1] := LspServerSpecMake('.py', 'pylsp', 'python', False);
end;

function Pub(const AUri, AMsg: string; ALine: Integer = 0;
  ASev: Integer = 1): string;
begin
  Result := '{"uri":"' + AUri + '","diagnostics":['
    + '{"range":{"start":{"line":' + IntToStr(ALine) +
    ',"character":1},"end":{"line":' + IntToStr(ALine) +
    ',"character":3}},"severity":' + IntToStr(ASev) +
    ',"message":"' + AMsg + '"}]}';
end;

function PubEmpty(const AUri: string): string;
begin
  Result := '{"uri":"' + AUri + '","diagnostics":[]}';
end;

procedure Build(var APort: TFakePort; var AStore: TEditorDiagnosticStore;
  var ASess: TEditorLspSession);
begin
  APort := TFakePort.Create;
  APort.FRefCount := 0;
  APort.FNoteHead := 0;
  AStore := TEditorDiagnosticStore.Create;
  ASess := TEditorLspSession.Create(APort, AStore);
  ASess.SetServerSpecs(SpecsStandard);
end;

procedure FreeAll(var APort: TFakePort; var AStore: TEditorDiagnosticStore;
  var ASess: TEditorLspSession);
begin
  ASess.Free;
  AStore.Free;
  APort.Free;
end;

{ ── ① 默认 off / Enabled 开关 ── }

procedure TestDefaultOff;
var
  Port: TFakePort;
  Store: TEditorDiagnosticStore;
  S: TEditorLspSession;
  St: TLspSessionStats;
begin
  Build(Port, Store, S);
  try
    CheckFalse(S.Enabled, 'default enabled off');
    CheckFalse(S.Active, 'default inactive');
    CheckEqual('', S.Uri, 'default uri empty');

    { off 时一切零副作用。 }
    S.DidOpenFile(kPathA, 'abc');
    S.DidEditFile(LspSessionEditMake(0, 0, 'x', 1));
    S.DidSaveFile;
    S.DidCloseFile;
    CheckFalse(S.PollNotifications, 'off poll false');
    CheckEqual(0, Port.NOpen, 'off no didOpen');
    CheckEqual(0, Port.NChange, 'off no didChange');
    CheckEqual(0, Port.NSave, 'off no didSave');
    CheckEqual(0, Port.NClose, 'off no didClose');
    CheckEqual(0, Store.Count, 'off no diagnostics');
    St := S.Stats;
    CheckEqual(Int64(0), St.NotificationsPolled, 'off no poll stat');

    { 开启后决议生效。 }
    S.SetEnabled(True);
    CheckTrue(S.Enabled, 'enabled on');
    S.DidOpenFile(kPathA, 'abc');
    CheckTrue(S.Active, 'active after open');
    CheckEqual(kUriA, S.Uri, 'uri bound');
    CheckEqual('pascal', S.LangId, 'lang id');
    CheckEqual(Int64(1), S.Version, 'version 1');
    CheckEqual(1, Port.NOpen, 'didOpen once');
    CheckEqual(kPathA, Port.OpenPath, 'didOpen path');
    CheckEqual('abc', Port.OpenText, 'didOpen text');
    CheckEqual('pascal', Port.OpenLang, 'didOpen lang');

    { 关闭 = 收文档 + 清组 + 变 inactive。 }
    Port.Enqueue('textDocument/publishDiagnostics', Pub(kUriA, 'boom'));
    CheckTrue(S.PollNotifications, 'publish while on');
    CheckEqual(1, Store.Count, 'one diagnostic');
    S.SetEnabled(False);
    CheckFalse(S.Enabled, 'enabled off again');
    CheckFalse(S.Active, 'inactive after disable');
    CheckEqual('', S.Uri, 'uri cleared');
    CheckEqual(1, Port.NClose, 'didClose on disable');
    CheckEqual(0, Store.Count, 'diagnostics cleared on disable');
    { 关闭后再发 Did* 依旧零副作用。 }
    S.DidOpenFile(kPathA, 'abc');
    CheckEqual(1, Port.NOpen, 'no didOpen after disable');
  finally
    FreeAll(Port, Store, S);
  end;
end;

{ ── ② 扩展名决议 ── }

procedure TestResolve;
var
  Port: TFakePort;
  Store: TEditorDiagnosticStore;
  S: TEditorLspSession;
  Specs: TLspServerSpecArray;
  Got: TLspServerSpecArray;
begin
  Build(Port, Store, S);
  try
    S.SetEnabled(True);
    { 大小写不敏感。 }
    S.DidOpenFile(kPathB, 'xyz');
    CheckTrue(S.Active, 'uppercase ext resolves');
    CheckEqual('pascal', S.LangId, 'uppercase lang');
    CheckEqual(kUriB, S.Uri, 'uppercase uri');
    S.DidCloseFile;

    { 未命中扩展名：fail-soft，零窄口调用。 }
    S.DidOpenFile('/w/a.txt', 'xyz');
    CheckFalse(S.Active, 'unknown ext inactive');
    CheckEqual('', S.Uri, 'unknown ext no uri');
    CheckEqual(1, Port.NOpen, 'unknown ext no didOpen');

    { 无扩展名。 }
    S.DidOpenFile('/w/Makefile', 'xyz');
    CheckFalse(S.Active, 'no ext inactive');

    { disabled / 空命令。 }
    SetLength(Specs, 2);
    Specs[0] := LspServerSpecMake('.pas', 'pasls', 'pascal', True);
    Specs[1] := LspServerSpecMake('.py', '', 'python', False);
    S.SetServerSpecs(Specs);
    S.DidOpenFile(kPathA, 'abc');
    CheckFalse(S.Active, 'disabled ext inactive');
    S.DidOpenFile('/w/x.py', 'abc');
    CheckFalse(S.Active, 'empty command inactive');
    CheckEqual(1, Port.NOpen, 'no didOpen for unusable specs');

    { 值语义回读 + 小写归一。 }
    SetLength(Specs, 1);
    Specs[0] := LspServerSpecMake('.PAS', 'pasls', 'pascal', False);
    S.SetServerSpecs(Specs);
    Got := S.ServerSpecs;
    CheckEqual(1, System.Length(Got), 'specs length');
    CheckEqual('.pas', Got[0].Extension, 'spec lowercased');
    CheckEqual('pasls', Got[0].Command, 'spec command');
    S.DidOpenFile(kPathA, 'abc');
    CheckTrue(S.Active, 'specs replaced works');
  finally
    FreeAll(Port, Store, S);
  end;
end;

{ ── ③ 文档生命周期 ── }

procedure TestLifecycle;
var
  Port: TFakePort;
  Store: TEditorDiagnosticStore;
  S: TEditorLspSession;
begin
  Build(Port, Store, S);
  try
    S.SetEnabled(True);
    S.DidOpenFile(kPathA, 'abc');
    CheckEqual(1, Port.NOpen, 'open 1');

    { 编辑：版本递增 + 跨度保真 + Gen 去重。 }
    S.DidEditFile(LspSessionEditMake(1, 2, 'XY', 1));
    CheckEqual(1, Port.NChange, 'change 1');
    CheckEqual(Int64(2), Port.ChangeVersion, 'change version 2');
    CheckEqual(kPathA, Port.ChangePath, 'change path');
    CheckEqual(Int64(1), Port.ChangeData.StartByte, 'change start byte');
    CheckEqual(Int64(2), Port.ChangeData.OldLen, 'change removed bytes');
    CheckEqual('XY', Port.ChangeData.NewText, 'change inserted text');
    CheckEqual(Int64(2), S.Version, 'session version 2');

    S.DidEditFile(LspSessionEditMake(1, 2, 'XY', 1));  { 同 Gen 丢弃 }
    CheckEqual(1, Port.NChange, 'duplicate Gen dropped');
    S.DidEditFile(LspSessionEditMake(5, 0, 'z', 0));   { 旧 Gen 丢弃 }
    CheckEqual(1, Port.NChange, 'stale Gen dropped');
    S.DidEditFile(LspSessionEditMake(5, 0, 'z', 2));
    CheckEqual(2, Port.NChange, 'new Gen applied');
    CheckEqual(Int64(3), Port.ChangeVersion, 'change version 3');
    CheckEqual(Int64(5), Port.ChangeData.StartByte, 'third change start');
    CheckEqual('z', Port.ChangeData.NewText, 'third change text');

    { 保存。 }
    S.DidSaveFile;
    CheckEqual(1, Port.NSave, 'save 1');
    CheckEqual(kPathA, Port.SavePath, 'save path');

    { 换文件：先关旧再开新，版本重置。 }
    S.DidOpenFile('/w/x.py', 'def f(): pass');
    CheckEqual(1, Port.NClose, 'close old on switch');
    CheckEqual(kPathA, Port.ClosePath, 'close old path');
    CheckEqual(2, Port.NOpen, 'open new');
    CheckEqual('python', S.LangId, 'new lang');
    CheckEqual(Int64(1), S.Version, 'version reset on switch');

    { Close：清绑定，版本归零。 }
    S.DidCloseFile;
    CheckEqual(2, Port.NClose, 'close 2');
    CheckFalse(S.Active, 'inactive after close');
    CheckEqual('', S.Uri, 'uri cleared');
    CheckEqual(Int64(0), S.Version, 'version 0');

    { 关后再操作零副作用。 }
    S.DidSaveFile;
    S.DidEditFile(LspSessionEditMake(0, 0, 'q', 9));
    CheckEqual(1, Port.NSave, 'save no-op after close');
    CheckEqual(2, Port.NChange, 'change no-op after close');
    S.DidCloseFile;
    CheckEqual(2, Port.NClose, 'close idempotent');
  finally
    FreeAll(Port, Store, S);
  end;
end;

{ ── ④ 通知泵分流 ── }

procedure TestNotificationRouting;
var
  Port: TFakePort;
  Store: TEditorDiagnosticStore;
  S: TEditorLspSession;
  Probe: TPublishProbe;
  St: TLspSessionStats;
begin
  Build(Port, Store, S);
  Probe := TPublishProbe.Create;
  Probe.Store := Store;
  try
    S.SetEnabled(True);
    S.SetPublishHandler(@Probe.Handle);
    S.DidOpenFile(kPathA, 'abcdefghij' + #10 + 'klmnopqrst');

    { 当前 URI → handler（精确字节 = line*10+character）。 }
    Port.Enqueue('textDocument/publishDiagnostics', Pub(kUriA, 'cur', 1, 1));
    CheckTrue(S.PollNotifications, 'current publish applied');
    CheckEqual(1, Probe.Calls, 'handler called');
    CheckEqual(1, Store.Count, 'current stored');
    CheckEqual(Int64(11), Store.Get(0).StartByte, 'current byte via handler');

    { 异 URI → 零字节 store（只留行列）。 }
    Port.Enqueue('textDocument/publishDiagnostics', Pub(kUriOther, 'other', 2, 3));
    CheckTrue(S.PollNotifications, 'other publish applied');
    CheckEqual(1, Probe.Calls, 'handler not called for other uri');
    CheckEqual(2, Store.Count, 'other stored');
    CheckEqual(2, Store.FileCount, 'two groups (multi-file)');
    CheckEqual(Int64(0), Store.Get(1).StartByte, 'other byte zero');
    CheckEqual(2, Store.Get(1).StartLine, 'other line kept');
    CheckEqual(1, Store.Get(1).StartCharacter, 'other char kept');

    { 非 publish 不误投；坏 JSON / 缺 uri 不误投。 }
    Port.Enqueue('window/logMessage', '{"type":3,"message":"hi"}');
    Port.Enqueue('textDocument/publishDiagnostics', 'not-json');
    Port.Enqueue('textDocument/publishDiagnostics', '{"diagnostics":[]}');
    CheckFalse(S.PollNotifications, 'no publish in junk batch');
    CheckEqual(2, Store.Count, 'junk does not add diagnostics');
    CheckEqual(1, Probe.Calls, 'junk does not call handler');
    St := S.Stats;
    CheckEqual(Int64(1), St.OtherNotifications, 'non-publish counted');
    CheckEqual(Int64(2), St.MalformedIgnored, 'malformed counted');

    { 空 diagnostics = 清该 URI 组（per-URI 整组替换）。 }
    Port.Enqueue('textDocument/publishDiagnostics', PubEmpty(kUriOther));
    CheckTrue(S.PollNotifications, 'empty publish applied');
    CheckEqual(1, Store.Count, 'other group cleared');
    CheckEqual(1, Store.FileCount, 'one group left');

    { Close 只清当前绑定组：先让异 URI 再有诊断。 }
    Port.Enqueue('textDocument/publishDiagnostics', Pub(kUriOther, 'again'));
    CheckTrue(S.PollNotifications, 'other back');
    CheckEqual(2, Store.FileCount, 'two groups again');
    S.DidCloseFile;
    CheckEqual(1, Store.FileCount, 'close clears only bound uri');
    CheckEqual(kUriOther, Store.FileUri(0), 'other group survives close');
  finally
    Probe.Free;
    FreeAll(Port, Store, S);
  end;
end;

{ ── ⑤ 有界泵：不丢条、不阻塞、多拍排空 ── }

procedure TestBoundedPump;
var
  Port: TFakePort;
  Store: TEditorDiagnosticStore;
  S: TEditorLspSession;
  I: Integer;
  St: TLspSessionStats;
begin
  Build(Port, Store, S);
  try
    S.SetEnabled(True);
    S.DidOpenFile(kPathA, 'abc');
    { 注入 70 条 publish（同 URI 整组替换，最终 1 条）+ 1 条非 publish。 }
    for I := 1 to 70 do
      Port.Enqueue('textDocument/publishDiagnostics',
        Pub(kUriA, 'm' + IntToStr(I)));
    Port.Enqueue('window/logMessage', '{"type":3}');

    CheckTrue(S.PollNotifications, 'tick1 applied');
    St := S.Stats;
    CheckEqual(Int64(kLspSessionMaxNotificationsPerTick),
      St.NotificationsPolled, 'tick1 capped at 64');
    CheckEqual(Int64(1), St.ThrottledTicks, 'tick1 throttled');
    CheckTrue(Port.Pending > 0, 'remaining queued, not dropped');

    CheckTrue(S.PollNotifications, 'tick2 drained rest');
    St := S.Stats;
    CheckEqual(Int64(71), St.NotificationsPolled, 'all 71 polled');
    CheckEqual(Int64(70), St.PublishesApplied, '70 publishes applied');
    CheckEqual(Int64(1), St.OtherNotifications, '1 other notification');
    CheckEqual(Int64(0), St.MalformedIgnored, 'no malformed');
    CheckEqual(0, Port.Pending, 'queue drained');
    CheckEqual(1, Store.Count, 'same-uri replace leaves one');

    { 空队列：poll False 且无新增计数。 }
    CheckFalse(S.PollNotifications, 'empty poll false');
    St := S.Stats;
    CheckEqual(Int64(71), St.NotificationsPolled, 'empty poll no extra');
  finally
    FreeAll(Port, Store, S);
  end;
end;

{ ── ⑥ 无 handler 降级：当前 URI 也走零字节 store ── }

procedure TestNoHandlerDegrade;
var
  Port: TFakePort;
  Store: TEditorDiagnosticStore;
  S: TEditorLspSession;
begin
  Build(Port, Store, S);
  try
    S.SetEnabled(True);
    S.DidOpenFile(kPathA, 'abc');
    Port.Enqueue('textDocument/publishDiagnostics', Pub(kUriA, 'degraded', 3));
    CheckTrue(S.PollNotifications, 'degrade publish applied');
    CheckEqual(1, Store.Count, 'degrade stored');
    CheckEqual(Int64(0), Store.Get(0).StartByte, 'degrade byte zero');
    CheckEqual(3, Store.Get(0).StartLine, 'degrade line kept');
    CheckEqual('degraded', Store.Get(0).Message, 'degrade message');
  finally
    FreeAll(Port, Store, S);
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui.session.lsp');
  T.Test('lsp session default off (T6.2 L4a)', @TestDefaultOff);
  T.Test('lsp session resolve (T6.2 L4a)', @TestResolve);
  T.Test('lsp session lifecycle (T6.2 L4a)', @TestLifecycle);
  T.Test('lsp session notification routing (T6.2 L4a)',
    @TestNotificationRouting);
  T.Test('lsp session bounded pump (T6.2 L4a)', @TestBoundedPump);
  T.Test('lsp session no handler degrade (T6.2 L4a)', @TestNoHandlerDegrade);
  if not T.Run then
    Halt(1);
end.
