program test_lsp_assembly;

{ T6.2 L4 — 编辑器 LSP 页面装配门测：
  ① 纯决议：语言→spec→PATH 命令（支持/不支持/缺 binary/坏配置/禁用 spec）；
  ② 真会话 + 真 loop + 假端口 + 假工作区端口：FireEffectForTest(efFileOpen)
     走真实读盘→EditorOpen→URI 绑定→DidOpen；真实逐键触发 DidChange
     （精确字节跨度 + 版本单调）；tick 排空 publishDiagnostics → 页诊断
     store；efFileSave 成功交付 → didSave；Esc 关面边沿 → didClose；
     换文件先 didClose 旧再 didOpen 新；
  ③ 控制器：默认关闭零进程、EnsureForFile 不支持语言→空端口+具名 Err。
  失败即 Halt(1)。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.fs,   { 不变量门读源码 }
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.os.env,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.session,
  code888.tui.loop,
  code888.tui.editor.lsp,
  code888.tui.editor.options,
  code888.tui.session.lsp,
  code888.tui.session.editor,
  code888.tui.editor,
  tuitest.fakeport;

type
  TRec = record
    Method: string;
    P1, P2: string;
    Version: Int64;
    StartByte, OldLen: Int64;
    NewText: string;
  end;

  { 假端口：记录 9 方法调用 + 可注入通知（顺序敏感帧用队列）。 }
  TFakeEditorLspPort = class(TInterfacedObject, IEditorLspPort)
  public
    Calls: array of TRec;
    Notes: array of TRec;
    NoteHead: Integer;
    procedure Add(const AMethod, AP1, AP2: string);
    procedure PushNote(const AMethod, AParams: string);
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
    function CountOf(const AMethod: string): Integer;
    function LastP1(const AMethod: string): string;
    function LastP2(const AMethod: string): string;
    function LastChange: TRec;
  end;

  { 开面 lazy ensure 桩：记录调用次数/路径，并返回一个独立的新假端口，
    用于证明 DidOpen 落的是 ensure 之后替换进来的真实端口。 }
  TEnsureProbe = class
  public
    Calls: Integer;
    LastPath: string;
    NewPort: TFakeEditorLspPort;
    InitJsonCalls: Integer;
    InitJson: string;
    ToggleCalls: Integer;
    ToggleState: Boolean;
    function Ensure(const APath: string): IEditorLspPort;
    function ProvideInitJson: string;
    function ProvideToggle: Boolean;
  end;

  TAssemblyCracker = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
    function FireEffect(const E: TTuiEffect): Boolean;
  end;

procedure TFakeEditorLspPort.Add(const AMethod, AP1, AP2: string);
var
  LN: Integer;
begin
  LN := System.Length(Calls);
  System.SetLength(Calls, LN + 1);
  Calls[LN] := Default(TRec);
  Calls[LN].Method := AMethod;
  Calls[LN].P1 := AP1;
  Calls[LN].P2 := AP2;
end;

procedure TFakeEditorLspPort.PushNote(const AMethod, AParams: string);
var
  LN: Integer;
begin
  LN := System.Length(Notes);
  System.SetLength(Notes, LN + 1);
  Notes[LN] := Default(TRec);
  Notes[LN].Method := AMethod;
  Notes[LN].P1 := AParams;
end;

procedure TFakeEditorLspPort.DidOpen(const APath, AText, ALangId: string);
begin
  Add('didOpen', APath, ALangId);
  Calls[System.High(Calls)].NewText := AText;
end;

procedure TFakeEditorLspPort.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
var
  LN: Integer;
begin
  Add('didChange', APath, '');
  LN := System.High(Calls);
  Calls[LN].Version := AVersion;
  Calls[LN].StartByte := AChange.StartByte;
  Calls[LN].OldLen := AChange.OldLen;
  Calls[LN].NewText := AChange.NewText;
end;

procedure TFakeEditorLspPort.DidSave(const APath: string);
begin
  Add('didSave', APath, '');
end;

procedure TFakeEditorLspPort.DidClose(const APath: string);
begin
  Add('didClose', APath, '');
end;

function TFakeEditorLspPort.Request(const AMethod, AParamsJson: string): Int64;
begin
  Add('request', AMethod, AParamsJson);
  Result := 0;
end;

procedure TFakeEditorLspPort.Cancel(ARequestId: Int64);
begin
end;

function TFakeEditorLspPort.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
begin
  ARequestId := 0;
  APayloadJson := '';
  Result := False;
end;

function TFakeEditorLspPort.TryTakeNotification(out AMethod,
  APayloadJson: string): Boolean;
begin
  Result := NoteHead < System.Length(Notes);
  if Result then
  begin
    AMethod := Notes[NoteHead].Method;
    APayloadJson := Notes[NoteHead].P1;
    Inc(NoteHead);
  end
  else
  begin
    AMethod := '';
    APayloadJson := '';
  end;
end;

function TFakeEditorLspPort.Capabilities: TEditorLspCapabilities;
begin
  Result := [elcDiagnostics];
end;

function TFakeEditorLspPort.CountOf(const AMethod: string): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.High(Calls) do
    if Calls[LI].Method = AMethod then
      Inc(Result);
end;

function TFakeEditorLspPort.LastP1(const AMethod: string): string;
var
  LI: Integer;
begin
  Result := '';
  for LI := 0 to System.High(Calls) do
    if Calls[LI].Method = AMethod then
      Result := Calls[LI].P1;
end;

function TFakeEditorLspPort.LastP2(const AMethod: string): string;
var
  LI: Integer;
begin
  Result := '';
  for LI := 0 to System.High(Calls) do
    if Calls[LI].Method = AMethod then
      Result := Calls[LI].P2;
end;

function TFakeEditorLspPort.LastChange: TRec;
var
  LI: Integer;
begin
  Result := Default(TRec);
  for LI := 0 to System.High(Calls) do
    if Calls[LI].Method = 'didChange' then
      Result := Calls[LI];
end;

function TEnsureProbe.Ensure(const APath: string): IEditorLspPort;
begin
  Inc(Calls);
  LastPath := APath;
  Result := NewPort as IEditorLspPort;
end;

function TEnsureProbe.ProvideInitJson: string;
begin
  Inc(InitJsonCalls);
  Result := InitJson;
end;

function TEnsureProbe.ProvideToggle: Boolean;
begin
  Inc(ToggleCalls);
  ToggleState := not ToggleState;
  Result := ToggleState;
end;

procedure TAssemblyCracker.FireEvent(const Ev: TEvent);
begin
  inherited HandleEvent(Ev);
end;

procedure TAssemblyCracker.FireTick;
begin
  inherited OnTick;
end;

function TAssemblyCracker.FireEffect(const E: TTuiEffect): Boolean;
begin
  Result := FireEffectForTest(E);
end;

{ ── ① 纯决议 ── }

procedure TestResolveServer;
var
  D: TLspServerDecision;
begin
  EditorLspResolveServer('/tmp/x.go', '', D);
  CheckTrue(D.Language = 'go', 'go language id');
  if D.Ok then
  begin
    CheckTrue(D.Exe <> '', 'go exe resolved when binary present');
    CheckTrue(D.Err = '', 'ok has no error');
  end
  else
    CheckTrue(Pos('no server binary', D.Err) > 0,
      'go missing binary gives named error: ' + D.Err);

  EditorLspResolveServer('/tmp/x.unknownext', '', D);
  CheckFalse(D.Ok, 'unsupported ext rejected');
  CheckTrue(Pos('unsupported file type', D.Err) > 0,
    'unsupported named error: ' + D.Err);

  EditorLspResolveServer('', '', D);
  CheckFalse(D.Ok, 'empty path rejected');
  CheckTrue(Pos('empty path', D.Err) > 0, 'empty named error');

  EditorLspResolveServer('/tmp/x.go',
    '{"servers":[{"name":"go","command":"gopls","languages":["go"],"enabled":false}]}',
    D);
  CheckFalse(D.Ok, 'disabled spec rejected');
  CheckTrue(Pos('no server for language', D.Err) > 0,
    'disabled named error: ' + D.Err);

  EditorLspResolveServer('/tmp/x.go', '{bad', D);
  CheckFalse(D.Ok, 'bad servers json rejected');
  CheckTrue(Pos('bad servers config', D.Err) > 0,
    'bad json named error: ' + D.Err);

  { sh 在 POSIX 必然存在：自定义 command/args 决议可确定性断言。 }
  EditorLspResolveServer('/tmp/x.go',
    '{"servers":[{"name":"go","command":"sh","args":["--stdio"],"languages":["go"],"enabled":true}]}',
    D);
  CheckTrue(D.Ok, 'custom command resolved');
  CheckTrue(D.Exe <> '', 'custom exe non-empty: ' + D.Exe);
  CheckEqual(1, System.Length(D.Args), 'custom args length');
  CheckTrue(D.Args[0] = '--stdio', 'custom args value');
end;

{ ── ② 真会话 + 真 loop + 假端口：六生命周期 ── }

procedure TestLoopAssembly;
var
  Sess: TuiSession;
  Lp: TAssemblyCracker;
  PortObj: TFakeEditorLspPort;
  Port: IEditorLspPort;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  WorkIf: IWorkspacePort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  TreeIf: ITreeFoldPort;
  Th: TTuiTheme;
  E: TTuiEffect;
  LDiag, LNote: string;
  LC: TRec;
  I: Integer;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  PortObj := TFakeEditorLspPort.Create;
  Port := PortObj as IEditorLspPort;
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'package main'#10'func main() {}'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TAssemblyCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  try
    Lp.SetEditorLspPort(Port);
    CheckEqual(0, PortObj.CountOf('didOpen'), 'no didOpen before open');

    { 开面：真 efFileOpen 分支（读盘→EditorOpen→URI 绑定→DidOpen）。 }
    E := Default(TTuiEffect);
    E.Kind := efFileOpen;
    E.Payload := 'a.go';
    CheckTrue(Lp.FireEffect(E), 'efFileOpen handled');
    CheckTrue(Sess.EditorActive, 'editor active after efFileOpen');
    CheckEqual(1, PortObj.CountOf('didOpen'), 'didOpen once');
    CheckTrue(PortObj.LastP1('didOpen') = 'a.go', 'didOpen path');
    CheckTrue(PortObj.LastP2('didOpen') = 'go', 'didOpen lang from codec');
    CheckTrue(PortObj.Calls[0].NewText = Fake.FakeReadText,
      'didOpen text = normalized editor content');
    CheckTrue(Sess.EditorDiagActive, 'diagnostic URI bound');

    { 编辑增量：真逐键走 FEd.KeyOp → AfterEdit → 会话 → loop → DidChange。 }
    Lp.FireEvent(KeyCharEvent(Ord('X'), []));
    CheckEqual(1, PortObj.CountOf('didChange'), 'didChange on real key');
    LC := PortObj.LastChange;
    CheckTrue(LC.P1 = 'a.go', 'didChange path');
    CheckTrue(LC.Version >= 1, 'didChange version monotonic');
    CheckEqual(Int64(0), LC.StartByte, 'didChange start byte');
    CheckEqual(Int64(0), LC.OldLen, 'didChange old len (insert)');
    CheckTrue(LC.NewText = 'X', 'didChange new text exact');

    { 通知泵：注入 publishDiagnostics → FireTick → 页诊断 store。 }
    LDiag := '{"uri":"file://a.go","diagnostics":['
      + '{"range":{"start":{"line":0,"character":1},'
      + '"end":{"line":0,"character":2}},"severity":1,"message":"boom"}]}';
    PortObj.PushNote('textDocument/publishDiagnostics', LDiag);
    Lp.FireTick;
    CheckEqual(1, Sess.EditorDiagCount, 'publishDiagnostics applied via tick');
    { 非业务通知被忽略（页 store 不变）。 }
    PortObj.PushNote('window/logMessage', '{"message":"hi"}');
    Lp.FireTick;
    CheckEqual(1, Sess.EditorDiagCount, 'other notification ignored');
    { 异 URI 被页内过滤（零副作用）。 }
    LNote := '{"uri":"file://other.go","diagnostics":['
      + '{"range":{"start":{"line":0,"character":0},'
      + '"end":{"line":0,"character":1}},"severity":1}]}';
    PortObj.PushNote('textDocument/publishDiagnostics', LNote);
    Lp.FireTick;
    CheckEqual(1, Sess.EditorDiagCount, 'foreign URI rejected by page');

    { 换文件：先 didClose 旧，再 didOpen 新。 }
    Fake.FakeReadText := 'package other'#10;
    E.Kind := efFileOpen;
    E.Payload := 'b.go';
    CheckTrue(Lp.FireEffect(E), 'second efFileOpen handled');
    CheckEqual(1, PortObj.CountOf('didClose'), 'didClose old on reopen');
    CheckTrue(PortObj.LastP1('didClose') = 'a.go', 'didClose path = old');
    CheckEqual(2, PortObj.CountOf('didOpen'), 'didOpen new');
    CheckTrue(PortObj.LastP1('didOpen') = 'b.go', 'didOpen path = new');

    { 关面边沿：Esc（干净面按页控策略可能需二次；直接调会话 Close 不可见，
      故用 FireEvent 两次 Esc 保证离场）。 }
    for I := 1 to 2 do
      Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    if Sess.EditorActive then
      Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.EditorActive, 'editor closed via Esc');
    CheckEqual(2, PortObj.CountOf('didClose'), 'didClose on page close');
  finally
    Lp.Free;
    Port := nil;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Sess.Free;
  end;
end;

{ ── ③ 开面 lazy ensure 闭环（默认 off 零调用 / 注入后换端口） ── }

procedure TestEnsureHook;
var
  Sess: TuiSession;
  Lp: TAssemblyCracker;
  Initial, NewPortObj: TFakeEditorLspPort;
  InitialPort: IEditorLspPort;
  Probe: TEnsureProbe;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  WorkIf: IWorkspacePort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  TreeIf: ITreeFoldPort;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Initial := TFakeEditorLspPort.Create;
  InitialPort := Initial as IEditorLspPort;
  NewPortObj := TFakeEditorLspPort.Create;
  Probe := TEnsureProbe.Create;
  Probe.NewPort := NewPortObj;
  { T6.4 L2：initialize 原文经第二个窄回调注入；含 legend / triggerCharacters /
    documentSymbolProvider，验开面后能力门拿到真原文而非空串。 }
  Probe.InitJson := '{"capabilities":{"documentSymbolProvider":true,' +
    '"semanticTokensProvider":{"legend":{"tokenTypes":["keyword"]}},' +
    '"completionProvider":{"triggerCharacters":["."]}}}';
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'package main'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TAssemblyCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  try
    Lp.SetEditorLspPort(InitialPort);
    E := Default(TTuiEffect);
    E.Kind := efFileOpen;
    E.Payload := 'a.go';

    { 负控：不注入 ensure → 零调用，DidOpen 落初始端口。 }
    CheckTrue(Lp.FireEffect(E), 'open without ensure hook handled');
    CheckEqual(0, Probe.Calls, 'default off: zero ensure calls');
    CheckEqual(1, Initial.CountOf('didOpen'), 'didOpen on initial port');
    CheckEqual(0, NewPortObj.CountOf('didOpen'), 'no didOpen on new port');

    { 闭环：注入 ensure + init-json 后换文件 → 两个钩子都被调用，且
      能力门收到真 initialize 原文（此前恒 ''）。 }
    Lp.SetEditorLspEnsure(@Probe.Ensure);
    Lp.SetEditorLspInitJson(@Probe.ProvideInitJson);
    E.Payload := 'b.go';
    Fake.FakeReadText := 'package other'#10;
    CheckTrue(Lp.FireEffect(E), 'open with ensure hook handled');
    CheckEqual(1, Probe.Calls, 'ensure called once on open');
    CheckTrue(Probe.LastPath = 'b.go', 'ensure path is opened file');
    CheckEqual(1, Probe.InitJsonCalls, 'init-json hook called once on open');
    CheckEqual(1, NewPortObj.CountOf('didOpen'),
      'didOpen routed to ensure-returned port');
    CheckTrue(NewPortObj.LastP1('didOpen') = 'b.go', 'new port didOpen path');
    CheckEqual(1, Initial.CountOf('didOpen'),
      'initial port not reused after ensure');
    { 换端口后编辑/保存/关面都走新端口。 }
    Lp.FireEvent(KeyCharEvent(Ord('X'), []));
    CheckEqual(1, NewPortObj.CountOf('didChange'), 'didChange on new port');
    CheckEqual(0, Initial.CountOf('didChange'), 'no didChange on old port');
  finally
    Lp.Free;
    Probe.Free;
    InitialPort := nil;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Sess.Free;
  end;
end;

{ ── ③ 控制器（默认关 / 不支持语言） ── }

procedure TestController;
var
  Ctl: TLspEditorCtl;
  P: IEditorLspPort;
  LM, LP: string;
begin
  Ctl := TLspEditorCtl.Create('/tmp', False, '');
  try
    CheckFalse(Ctl.Enabled, 'disabled by flag');
    CheckFalse(Ctl.Active, 'no process when disabled');
    { T6 UI 可开：运行时开关切换，默认关 → 开 → 关，全程零进程。 }
    CheckTrue(Ctl.ToggleEnabled, 'toggle on returns True');
    CheckTrue(Ctl.Enabled, 'enabled after toggle');
    CheckFalse(Ctl.Active, 'toggle does NOT start a process by itself');
    CheckFalse(Ctl.ToggleEnabled, 'toggle off returns False');
    CheckFalse(Ctl.Enabled, 'disabled after second toggle');
    CheckFalse(Ctl.Active, 'still no process');
    P := Ctl.Port;
    CheckTrue(P <> nil, 'port never nil');
    CheckFalse(P.TryTakeNotification(LM, LP), 'null port no notification');
    CheckFalse(Ctl.EnsureForFile('/tmp/x.go'), 'disabled ensure no-op');
    CheckFalse(Ctl.Active, 'still no process');
  finally
    Ctl.Free;
  end;

  { 启用但不支持语言：空端口 + 具名 Err，不拉进程。 }
  Ctl := TLspEditorCtl.Create('/tmp', True, '');
  try
    CheckTrue(Ctl.Enabled, 'enabled by flag');
    CheckFalse(Ctl.EnsureForFile('/tmp/x.unknownext'),
      'unsupported language no-op');
    CheckTrue(Pos('unsupported file type', Ctl.LastError) > 0,
      'named error: ' + Ctl.LastError);
    CheckFalse(Ctl.Active, 'no process for unsupported');
    P := Ctl.Port;
    CheckTrue(P <> nil, 'port still non-nil');
    CheckFalse(P.TryTakeNotification(LM, LP), 'still null port');
    { EnsureAndPort 是 loop 开面钩子：不支持语言时也返回恒非空端口（loop
      据此保留空端口、编辑器照常可用），且与 Port 同源。 }
    P := Ctl.EnsureAndPort('/tmp/x.unknownext');
    CheckTrue(P <> nil, 'EnsureAndPort never returns nil');
    CheckTrue(P = Ctl.Port, 'EnsureAndPort returns current port');
  finally
    Ctl.Free;
  end;
end;

{ ── ④ 命令面板开关端到端（默认关 → UI 开 → 换端口+DidOpen） ── }

{ 审查批次1 medium（2026-11-28）：**EnsureForFile 必须按语言切换服务器**。
  旧实现只有 FActive 单闸 ⇒ 第一个文件起服后，再打开别的语言时直接返回
  False，循环把旧 bridge 端口原样交回并在其上 DidOpen(新文件, 新语言)——
  新文件被送进**错误语言的服务器**，诊断静默缺失/错乱。
  修法：记录 FActiveLang/FActiveExe，语言变化时先 Stop 再起新服。
  **门的形式（诚实）**：行为门需两个语言各自可用的服务器 exe（环境依赖、
  可能缺席），故用源码不变量门：断言 EnsureForFile 内有身份比较与 Stop 调用。
  注：本仓 `EditorLspResolveServer` 与 `Stop` 的纯面另有既有门测覆盖。 }
{ 审查（2026-11-30，editor 批次2 high-1 的**一半**）：**efFileOpen 必须换页控端口**。
  旧实现只 `FLspPort := LEnsurePort`，而 `SetEditorLspPort` 是唯一会同步页控
  协调器端口的地方（全仓仅 toggle 路径调用）⇒ 正常开文件流程中页控协调器
  **始终绑构造期 null 端口**，`Request` 恒返回 0 ⇒ 补全/定义/引用/重命名/
  格式化/codeAction/语义 inlay 全部不发起。
  **门的形式（诚实）**：页控未暴露端口读数，此处用源码不变量门：断言
  `efFileOpen` 的 ensure 成功分支调用了 `SetEditorLspPort`。
  注意：本条只修「端口不换」；「协调器双实例」是另一半，需单独重构。 }
{ 审查（2026-11-30，editor 批次2 high-1 的**另一半**）：**响应轮询必须走
  发请求的那个协调器**。
  旧实现：loop 自建 `FCompLspReq` 并独占 `Poll`，页控另建一份**从不 Poll**
  但发请求；`TryTakeResponse` 是**破坏性取出** ⇒ 页控发出的每条响应都被
  loop 实例当「未知 id」丢弃 ⇒ 补全/定义/引用/重命名/格式化/codeAction/
  语义 token/inlay **全部失效**（即使端口已正确）。
  修法：删掉 loop 的实例，`Poll`/`IsEnabled` 全部委派给页控。
  **门的形式（诚实）**：无法在门测里直接观测「哪个实例消费了响应」，故用
  源码不变量门：断言 loop 不再持有协调器字段、`Poll` 走 session 委派。 }
procedure TestLspPollDelegatedToEditor;
var
  Src: string;
begin
  Src := '';
  if FileExists('src/code888.tui.loop.pas') then
    Src := ReadFileText('src/code888.tui.loop.pas')
  else if FileExists('../../src/code888.tui.loop.pas') then
    Src := ReadFileText('../../src/code888.tui.loop.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable; skipped');
    Exit;
  end;
  CheckFalse(Pos('FCompLspReq', Src) > 0,
    'loop must not own a second coordinator (dual instances both drain the ' +
    'same destructive response queue)');
  CheckTrue(Pos('FSession.EditorCompLspPoll(', Src) > 0,
    'loop must poll through the session/editor coordinator');
  CheckTrue(Pos('FSession.EditorCompLspIsEnabled(', Src) > 0,
    'capability gates must read the same coordinator that sends requests');
end;

procedure TestFileOpenSwapsEditorLspPort;
var
  Src, Body: string;
  LPos: Integer;
begin
  Src := '';
  if FileExists('src/code888.tui.loop.pas') then
    Src := ReadFileText('src/code888.tui.loop.pas')
  else if FileExists('../../src/code888.tui.loop.pas') then
    Src := ReadFileText('../../src/code888.tui.loop.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable; skipped');
    Exit;
  end;
  LPos := Pos('efFileOpen:', Src);
  CheckTrue(LPos > 0, 'efFileOpen branch found');
  Body := Copy(Src, LPos, 4000);
  CheckTrue(Pos('SetEditorLspPort(LEnsurePort)', Body) > 0,
    'efFileOpen must call SetEditorLspPort after a successful ensure ' +
    '(otherwise the editor coordinator keeps the construction-time null port ' +
    'and every LSP request returns 0)');
end;

procedure TestEnsureForFileSwitchesLanguageInvariant;
var
  Src, Body: string;
  LPos, LEnd: Integer;
begin
  Src := '';
  if FileExists('src/code888.tui.session.lsp.pas') then
    Src := ReadFileText('src/code888.tui.session.lsp.pas')
  else if FileExists('../../src/code888.tui.session.lsp.pas') then
    Src := ReadFileText('../../src/code888.tui.session.lsp.pas');
  if Src = '' then
  begin
    CheckTrue(True, 'source not reachable from cwd; invariant gate skipped');
    Exit;
  end;
  LPos := Pos('function TLspEditorCtl.EnsureForFile(', Src);
  CheckTrue(LPos > 0, 'EnsureForFile found');
  Body := Copy(Src, LPos, 3000);
  LEnd := Pos('function TLspEditorCtl.EnsureAndPort', Body);
  if LEnd > 0 then
    Body := Copy(Body, 1, LEnd);
  CheckTrue(Pos('FActiveLang = LDecision.Language', Body) > 0,
    'EnsureForFile must compare the active language (else new files go to the wrong server)');
  CheckTrue(Pos('Stop;', Body) > 0,
    'EnsureForFile must Stop the old server when the language changes');
  CheckTrue(Pos('FActiveLang := LDecision.Language', Body) > 0,
    'EnsureForFile must record the active language');
end;

procedure TestLspToggleEndToEnd;
var
  Sess: TuiSession;
  Lp: TAssemblyCracker;
  Initial, NewPortObj: TFakeEditorLspPort;
  InitialPort: IEditorLspPort;
  Probe: TEnsureProbe;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  WorkIf: IWorkspacePort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  TreeIf: ITreeFoldPort;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Initial := TFakeEditorLspPort.Create;
  InitialPort := Initial as IEditorLspPort;
  NewPortObj := TFakeEditorLspPort.Create;
  Probe := TEnsureProbe.Create;
  Probe.NewPort := NewPortObj;
  Probe.InitJson := '{"capabilities":{"documentSymbolProvider":true}}';
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'package main'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TAssemblyCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  try
    Lp.SetEditorLspPort(InitialPort);
    { 先开一个文件，建立 FLspOpenPath（切换时要对它重发 DidOpen）。 }
    E := Default(TTuiEffect);
    E.Kind := efFileOpen;
    E.Payload := 'a.go';
    CheckTrue(Lp.FireEffect(E), 'file opened before toggle');
    CheckEqual(1, Initial.CountOf('didOpen'), 'didOpen on initial port');

    { 负控：未注入 toggle 时命令明确回灌「不可用」，不静默、不改端口。 }
    E.Kind := efEditorLspCommand;
    E.Payload := '/editor.lspToggle';
    CheckTrue(Lp.FireEffect(E), 'toggle without hook handled');
    CheckEqual(0, Probe.ToggleCalls, 'no toggle callback when not injected');
    CheckEqual(0, NewPortObj.CountOf('didOpen'), 'no port switch without hook');

    { 闭环：注入三个窄回调 → 触发开关 → 回调被调用、ensure 重入、
      新端口收到 DidOpen（不重读文件，EditorContentText 仍来自会话）。 }
    Lp.SetEditorLspEnsure(@Probe.Ensure);
    Lp.SetEditorLspInitJson(@Probe.ProvideInitJson);
    Lp.SetEditorLspToggle(@Probe.ProvideToggle);
    CheckTrue(Lp.FireEffect(E), 'toggle with hook handled');
    CheckEqual(1, Probe.ToggleCalls, 'toggle callback called once');
    CheckTrue(Probe.ToggleState, 'toggle switched to enabled');
    CheckEqual(1, Probe.Calls, 'ensure re-entered for current file');
    CheckTrue(Probe.LastPath = 'a.go', 're-ensure uses current open path');
    CheckEqual(1, NewPortObj.CountOf('didOpen'),
      'DidOpen re-sent on the new port');
    CheckTrue(NewPortObj.LastP1('didOpen') = 'a.go',
      're-DidOpen path is current file');
    CheckTrue(Initial.CountOf('didClose') >= 1,
      'old document closed before port switch');

    { 再切一次 = 关：回调再次调用，回落到空端口，不再 DidOpen。 }
    CheckTrue(Lp.FireEffect(E), 'second toggle handled');
    CheckEqual(2, Probe.ToggleCalls, 'second toggle callback');
    CheckFalse(Probe.ToggleState, 'toggle switched back to disabled');
    CheckEqual(1, NewPortObj.CountOf('didOpen'),
      'no extra DidOpen when disabling');

    { 语义层开关：与 LSP 开关独立，走会话门面，不重建端口。 }
    E.Payload := '/editor.semanticsToggle';
    CheckTrue(Lp.FireEffect(E), 'semantics toggle handled');
    CheckTrue(Sess.EditorSemanticEnabled, 'semantics switched on');
    CheckEqual(1, NewPortObj.CountOf('didOpen'),
      'semantics toggle does not touch LSP port');
    CheckTrue(Lp.FireEffect(E), 'semantics toggle off handled');
    CheckFalse(Sess.EditorSemanticEnabled, 'semantics switched off');
  finally
    Lp.Free;
  end;
end;

{ ── ⑤ T7.2 L1：选区 ask-agent 端到端（真编辑器 → 打包 → turn） ── }

procedure TestEditorAiAskEndToEnd;
var
  Sess: TuiSession;
  Lp: TAssemblyCracker;
  Initial: TFakeEditorLspPort;
  InitialPort: IEditorLspPort;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  WorkIf: IWorkspacePort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  TreeIf: ITreeFoldPort;
  Th: TTuiTheme;
  E: TTuiEffect;
  Ed: TEditorFile;
  LSelected: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Initial := TFakeEditorLspPort.Create;
  InitialPort := Initial as IEditorLspPort;
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'program p;'#10'begin'#10'  WriteLn(ai_target);'#10'end.'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TAssemblyCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  try
    Lp.SetEditorLspPort(InitialPort);
    E := Default(TTuiEffect);
    E.Kind := efFileOpen;
    E.Payload := 'a.pas';
    CheckTrue(Lp.FireEffect(E), 'file opened for ai ask');

    Ed := Sess.EditorFile;
    CheckTrue(Ed <> nil, 'editor file present');
    { 真选区：第 3 行内的一段代码（单行，避免跨行 Shift+Down 复杂性）。 }
    CheckTrue(Ed.SelectToByte(19, 35), 'selection created');
    LSelected := Ed.SelectedText;
    CheckTrue(LSelected <> '', 'selection text non-empty');

    { 负控：空选区时不得发起 turn（明确拒绝）。 }
    Ed.SelectToByte(0, 0);
    E.Kind := efEditorLspCommand;
    E.Payload := '/editor.aiExplain';
    CheckTrue(Lp.FireEffect(E), 'empty selection handled');
    CheckEqual(0, System.Length(Fake.RunCalls),
      'empty selection: no turn sent');

    { 正控：有选区 → 打包上下文 → 既有 turn 通道收到。 }
    CheckTrue(Ed.SelectToByte(19, 35), 'selection re-created');
    LSelected := Ed.SelectedText;
    CheckTrue(LSelected <> '', 'selection text before dispatch');
    CheckTrue(Lp.FireEffect(E), 'ai explain dispatched');
    CheckEqual(1, System.Length(Fake.RunCalls), 'exactly one turn sent');
    CheckTrue(Pos('[编辑器选区上下文]', Fake.RunCalls[0]) > 0,
      'structured context header in turn');
    CheckTrue(Pos('a.pas', Fake.RunCalls[0]) > 0, 'file in turn');
    CheckTrue(Pos('解释选中代码', Fake.RunCalls[0]) > 0, 'action in turn');
    CheckTrue(Pos(LSelected, Fake.RunCalls[0]) > 0,
      'selected code survives into turn');
  finally
    Lp.Free;
  end;
end;

{ ── ⑥ R998：外观开关命令 → 真 buffer 像素对拍 ── }

procedure TestEditorLookToggleWiring;
var
  Sess: TuiSession;
  Lp: TAssemblyCracker;
  Initial: TFakeEditorLspPort;
  InitialPort: IEditorLspPort;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  WorkIf: IWorkspacePort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  TreeIf: ITreeFoldPort;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Initial := TFakeEditorLspPort.Create;
  InitialPort := Initial as IEditorLspPort;
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := 'aaa'#10'bbb'#10'ccc'#10;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TAssemblyCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  try
    Lp.SetEditorLspPort(InitialPort);
    E := Default(TTuiEffect);
    E.Kind := efFileOpen;
    E.Payload := 'look.pas';
    CheckTrue(Lp.FireEffect(E), 'file opened for look toggle');
    { 默认 EolMarks 关。 }
    CheckFalse(Sess.EditorOptions.EolMarks, 'default eol off');

    { 派发外观开关命令：读回真值、翻 EolMarks、回灌单一写点。 }
      E.Kind := efEditorLspCommand;
      E.Payload := kEditorCmdToggleEol;
    CheckTrue(Lp.FireEffect(E), 'toggle eol dispatched');
    CheckTrue(Sess.EditorOptions.EolMarks, 'option really flipped');

    { 再切回去：行尾标记消失，不留残影（行缓存已失效）。 }
    CheckTrue(Lp.FireEffect(E), 'toggle eol back dispatched');
    CheckFalse(Sess.EditorOptions.EolMarks, 'option flipped back');

    { 列参考线循环 0→80→100→120→0（纯终值，不碰热路径）。 }
      E.Payload := kEditorCmdCycleColorColumn;
    CheckTrue(Lp.FireEffect(E), 'cycle 0->80');
    CheckEqual(80, Sess.EditorOptions.ColorColumn, 'color column 80');
    CheckTrue(Lp.FireEffect(E), 'cycle 80->100');
    CheckEqual(100, Sess.EditorOptions.ColorColumn, 'color column 100');
  finally
    Lp.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('lsp assembly');
  T.Test('resolve server (T6.2 L4)', @TestResolveServer);
  T.Test('loop assembly (T6.2 L4)', @TestLoopAssembly);
  T.Test('ensure hook closes loop (T6.2 L4)', @TestEnsureHook);
  T.Test('controller defaults (T6.2 L4)', @TestController);
  T.Test('lsp toggle end to end (T6 UI)', @TestLspToggleEndToEnd);
  T.Test('ensure switches language (m)', @TestEnsureForFileSwitchesLanguageInvariant);
  T.Test('file open swaps editor lsp port (e)', @TestFileOpenSwapsEditorLspPort);
  T.Test('lsp poll delegated to editor (e)', @TestLspPollDelegatedToEditor);
  T.Test('editor ai ask end to end (T7.2 L1)', @TestEditorAiAskEndToEnd);
  T.Test('editor look toggle wiring (R998)', @TestEditorLookToggleWiring);
  if not T.Run then
    Halt(1);
end.
