unit code888.tui.session.lsp;

{**
 * session.lsp — 编辑器 LSP 会话编排 + 页面装配（T6.2 L4a/L4b，单一 owner）。
 *
 * 两层并存、职责不重叠：
 *   · `TEditorLspSession`（L4a，纯编排）：借用 `IEditorLspPort` + 共享
 *     `TEditorDiagnosticStore`，把「扩展名决议 / 文档生命周期 / 有界通知泵 /
 *     多 URI 分流」收敛成零 IO、零线程、可独立门测的模型；
 *   · `TLspEditorCtl`（L4b，真实 owner）：按语言决议服务器并创建
 *     `TLspClient` + `IEditorLspPort`（bridge 借用 client），未启用/失败回落
 *     `TEditorLspNullPort`；端口只经窄口消费，UI 永不碰 layer 3 client。
 *
 * 复用（全局规则 §8）：
 *   · 语言表 = `tools.lsp.codec.LspLanguageForFile`，命令表 =
 *     `DefaultLspServers`/`TryParseLspServers`，可执行查找 = `LspFindExe`，
 *     URI = `tui.lsp.bridge.LspPathToUri`（与 DidOpen 同源，实测逐字节相等）；
 *   · 诊断精确模型 = `tui.editor.diagnostics`，端口契约 = `tui.editor.lsp`；
 *   · 进程/帧/队列 = `code888.lsp.transport/client` + `code888.tui.lsp.bridge`。
 *
 * 设计裁决（CONTRACT §93）：会话级单点 owner、数据单向（worker → 每 tick
 * 有界轮询 → store）、默认 off / fail-soft、生命周期与会话同绑、按扩展名
 * lazy 起服务器，不预拉起全部。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.editor.lsp,
  code888.tui.editor.diagnostics,
  code888.tui.lsp.bridge,
  code888.lsp.client,
  code888.lsp.transport,
  code888.tools.lsp,
  code888.tools.lsp.codec,
  nextpas.core.base,
  nextpas.core.os.env,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.path;

const
  { 每帧通知消费上限：防一次大刷新刷屏，余量留下一拍（不丢条）。 }
  kLspSessionMaxNotificationsPerTick = 64;
  { 总开关（env 单源）：默认关，`1` 开。关闭 → 恒空端口，零进程零轮询。 }
  kEnvLspEnabled = 'CODE888_TUI_LSP_ENABLED';
  { 自定义 servers JSON（TryParseLspServers 形状）；为空即 DefaultLspServers。 }
  kEnvLspServers = 'CODE888_TUI_LSP_SERVERS';

type
  { 扩展名决议表（大小写不敏感；Disabled/空命令 fail-soft）。 }
  TLspServerSpec = record
    Extension: string;
    Command: string;
    LangId: string;
    Disabled: Boolean;
  end;
  TLspServerSpecArray = array of TLspServerSpec;

  { 一次编辑（字节跨度 + 内容世代，供 Gen 去重）。 }
  TLspSessionEdit = record
    StartByte, OldLen: Int64;
    NewText: string;
    Gen: Int64;
  end;

  { 当前 URI 的 publish 处理器（L4b 接页控精确行表；nil 时降级零字节 store）。 }
  TLspPublishHandler = function(const AParamsJson: string): Boolean of object;

  TLspSessionStats = record
    NotificationsPolled: Int64;
    PublishesApplied: Int64;
    OtherNotifications: Int64;
    MalformedIgnored: Int64;
    ThrottledTicks: Int64;
  end;

  { ── L4a 纯编排模型（借用端口与 store，不拥有） ── }
  TEditorLspSession = class
  private
    FPort: IEditorLspPort;
    FStore: TEditorDiagnosticStore;
    FSpecs: TLspServerSpecArray;
    FEnabled: Boolean;
    FActive: Boolean;
    FPath, FUri, FLangId: string;
    FVersion: Int64;
    FLastGen: Int64;
    FOnPublish: TLspPublishHandler;
    FStats: TLspSessionStats;
    function ResolveSpec(const APath: string;
      out ASpec: TLspServerSpec): Boolean;
  public
    constructor Create(const APort: IEditorLspPort;
      const AStore: TEditorDiagnosticStore);
    procedure SetServerSpecs(const ASpecs: TLspServerSpecArray);
    function ServerSpecs: TLspServerSpecArray;
    procedure SetEnabled(AValue: Boolean);
    function Enabled: Boolean;
    function Active: Boolean;
    function Uri: string;
    function LangId: string;
    function Version: Int64;
    procedure SetPublishHandler(AHandler: TLspPublishHandler);
    function Stats: TLspSessionStats;
    { 文档生命周期：开→改→存→关；换文件先关后开，版本/绑定重置。 }
    procedure DidOpenFile(const APath, AText: string);
    procedure DidEditFile(const AEdit: TLspSessionEdit);
    procedure DidSaveFile;
    procedure DidCloseFile;
    { 每帧有界排空通知；返回本拍是否有 publish 应用（供求重渲）。 }
    function PollNotifications: Boolean;
  end;

function LspServerSpecMake(const AExtension, ACommand, ALangId: string;
  ADisabled: Boolean): TLspServerSpec;
function LspSessionEditMake(AStartByte, AOldLen: Int64;
  const ANewText: string; AGen: Int64): TLspSessionEdit;

  { ── L4b 真实 owner ── }
type
  TLspServerDecision = record
    Ok: Boolean;
    Language: string;
    Exe: string;
    Args: TStringArray;
    Err: string;
  end;

{ 纯决议：APath → language → spec → PATH 首个可达命令（零 IO/进程）。 }
function EditorLspResolveServer(const APath: string;
  const AServersJson: string; out ADecision: TLspServerDecision): Boolean;

type
  TLspEditorCtl = class
  private
    FClient: TLspClientBase;
    FPort: IEditorLspPort;
    FEnabled: Boolean;
    FActive: Boolean;
    FErr: string;
    FRoot: string;
    FServersJson: string;
    { 审查批次1 medium（2026-11-28）：**当前服务器的身份**。
      旧实现只有 FActive 单闸 ⇒ 第一个文件（如 .pas）起服后，再打开
      .ts/.py 时 EnsureForFile 直接返回 False，循环把旧 bridge 端口原样交回
      并在其上 DidOpen(新文件, 'typescript')——新文件被送进**错误语言的
      服务器**，诊断静默缺失或错乱，LastError 仍为空。
      现记录决议出的 Language/Exe，语言变化时先 Stop 再按新决议启动。 }
    FActiveLang: string;
    FActiveExe: string;
  public
    constructor Create(const ARoot: string;
      AEnabled: Boolean; const AServersJson: string);
    destructor Destroy; override;
    function Port: IEditorLspPort;
    function Enabled: Boolean;
    function Active: Boolean;
    function LastError: string;
    { T6 UI 可开：运行时切换启用态。关 → Stop（撤进程、回落空端口）；
      开 → 只置标志，由 loop 对当前文件重放 efFileOpen 触发 EnsureForFile。
      不在此处起进程（与构造期「不起进程」同纪律）。 }
    procedure SetEnabled(AValue: Boolean);
    { 命令面板开关：切换并返回新状态（loop 窄回调的唯一实现）。 }
    function ToggleEnabled: Boolean;
    { 按路径尝试启用服务器（构造时不起进程；同一语言只起一次）。 }
    function EnsureForFile(const APath: string): Boolean;
    { 开面装配钩子：EnsureForFile 后返回当前 Port。供 loop 在 DidOpen 前
      取到**真实 bridge 端口**（构造期注入的是静态空端口快照）。 }
    function EnsureAndPort(const APath: string): IEditorLspPort;
    { T6.4 L2：握手后的 initialize 结果原文（capabilities / legend /
      triggerCharacters / documentSymbolProvider 的唯一真源）。转发 client
      的现成值；未启动时为空串。loop 经独立窄回调取用，不污染
      IEditorLspPort 的 15 个实现类。 }
    function InitResultJson: string;
    procedure Stop;
  end;

implementation

{ ── 纯构造助手 ── }

function LspServerSpecMake(const AExtension, ACommand, ALangId: string;
  ADisabled: Boolean): TLspServerSpec;
begin
  Result.Extension := LowerCase(AExtension);
  Result.Command := ACommand;
  Result.LangId := ALangId;
  Result.Disabled := ADisabled;
end;

function LspSessionEditMake(AStartByte, AOldLen: Int64;
  const ANewText: string; AGen: Int64): TLspSessionEdit;
begin
  Result.StartByte := AStartByte;
  Result.OldLen := AOldLen;
  Result.NewText := ANewText;
  Result.Gen := AGen;
end;

function PublishUri(const AParamsJson: string; out AUri: string): Boolean;
var
  LDoc: IJsonDocument;
  LRoot: TJsonValue;
begin
  Result := False;
  AUri := '';
  if AParamsJson = '' then
    Exit;
  LDoc := JsonParse(AParamsJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if not LRoot.ObjectHas('uri') then
    Exit;
  AUri := code888.tools.lsp.codec.ViewStr(LRoot.ObjectGet('uri'));
  Result := AUri <> '';
end;

{ ── L4a TEditorLspSession ── }

constructor TEditorLspSession.Create(const APort: IEditorLspPort;
  const AStore: TEditorDiagnosticStore);
begin
  inherited Create;
  FPort := APort;
  FStore := AStore;
  FSpecs := nil;
  FEnabled := False;
  FActive := False;
  FPath := '';
  FUri := '';
  FLangId := '';
  FVersion := 0;
  FLastGen := -1;
  FOnPublish := nil;
  FStats := Default(TLspSessionStats);
end;

procedure TEditorLspSession.SetServerSpecs(const ASpecs: TLspServerSpecArray);
var
  LI: Integer;
begin
  System.SetLength(FSpecs, System.Length(ASpecs));
  for LI := 0 to System.High(ASpecs) do
    FSpecs[LI] := LspServerSpecMake(ASpecs[LI].Extension,
      ASpecs[LI].Command, ASpecs[LI].LangId, ASpecs[LI].Disabled);
end;

function TEditorLspSession.ServerSpecs: TLspServerSpecArray;
var
  LI: Integer;
begin
  System.SetLength(Result, System.Length(FSpecs));
  for LI := 0 to System.High(FSpecs) do
    Result[LI] := FSpecs[LI];
end;

procedure TEditorLspSession.SetEnabled(AValue: Boolean);
begin
  if FEnabled = AValue then
    Exit;
  FEnabled := AValue;
  if (not FEnabled) and FActive then
    DidCloseFile;
end;

function TEditorLspSession.Enabled: Boolean;
begin
  Result := FEnabled;
end;

function TEditorLspSession.Active: Boolean;
begin
  Result := FActive;
end;

function TEditorLspSession.Uri: string;
begin
  Result := FUri;
end;

function TEditorLspSession.LangId: string;
begin
  Result := FLangId;
end;

function TEditorLspSession.Version: Int64;
begin
  Result := FVersion;
end;

procedure TEditorLspSession.SetPublishHandler(AHandler: TLspPublishHandler);
begin
  FOnPublish := AHandler;
end;

function TEditorLspSession.Stats: TLspSessionStats;
begin
  Result := FStats;
end;

function TEditorLspSession.ResolveSpec(const APath: string;
  out ASpec: TLspServerSpec): Boolean;
var
  LExt, LBase: string;
  LI, LDot: Integer;
begin
  Result := False;
  LBase := ExtractFileName(APath);
  LDot := 0;
  for LI := System.Length(LBase) downto 1 do
    if LBase[LI] = '.' then
    begin
      LDot := LI;
      Break;
    end;
  if LDot = 0 then
    Exit;
  LExt := LowerCase(System.Copy(LBase, LDot, MaxInt));
  for LI := 0 to System.High(FSpecs) do
    if (FSpecs[LI].Extension = LExt) and (not FSpecs[LI].Disabled) and
      (FSpecs[LI].Command <> '') and (FSpecs[LI].LangId <> '') then
    begin
      ASpec := FSpecs[LI];
      Exit(True);
    end;
end;

procedure TEditorLspSession.DidCloseFile;
begin
  { 幂等收尾：SetEnabled(False) 也走这里（FEnabled 已置 False），故不按
    Enabled 早退；off 态下 FActive/FUri/FPath 均为空，天然零副作用。 }
  if FActive and (FPort <> nil) and (FPath <> '') then
    FPort.DidClose(FPath);
  if (FStore <> nil) and (FUri <> '') then
    FStore.Clear(FUri);              { 只清当前绑定组，多文件其余组保留 }
  FActive := False;
  FPath := '';
  FUri := '';
  FLangId := '';
  FVersion := 0;
  FLastGen := -1;
end;

procedure TEditorLspSession.DidOpenFile(const APath, AText: string);
var
  LSpec: TLspServerSpec;
begin
  if not FEnabled then
    Exit;
  DidCloseFile;                       { 换文件先关后开，幂等 }
  if (FPort = nil) or (not ResolveSpec(APath, LSpec)) then
    Exit;                             { 未命中扩展名：fail-soft，零窄口调用 }
  FPath := APath;
  FUri := LspPathToUri(APath);
  FLangId := LSpec.LangId;
  FVersion := 1;
  FLastGen := -1;
  FActive := True;
  FPort.DidOpen(APath, AText, FLangId);
end;

procedure TEditorLspSession.DidEditFile(const AEdit: TLspSessionEdit);
var
  LChange: TEditorLspChange;
begin
  if (not FEnabled) or (not FActive) or (FPort = nil) then
    Exit;
  if AEdit.Gen <= FLastGen then
    Exit;                             { 同代/旧代重放丢弃 }
  FLastGen := AEdit.Gen;
  Inc(FVersion);
  LChange := EditorLspChangeMake(AEdit.StartByte, AEdit.OldLen,
    AEdit.NewText);
  FPort.DidChange(FPath, FVersion, LChange);
end;

procedure TEditorLspSession.DidSaveFile;
begin
  if (not FEnabled) or (not FActive) or (FPort = nil) then
    Exit;
  FPort.DidSave(FPath);
end;

function TEditorLspSession.PollNotifications: Boolean;
var
  LMethod, LParams, LUri: string;
  LN, LApplied: Integer;
begin
  Result := False;
  if (not FEnabled) or (FPort = nil) then
    Exit;
  LN := 0;
  LApplied := 0;
  while LN < kLspSessionMaxNotificationsPerTick do
  begin
    if not FPort.TryTakeNotification(LMethod, LParams) then
      Break;
    Inc(LN);
    Inc(FStats.NotificationsPolled);
    if LMethod <> 'textDocument/publishDiagnostics' then
    begin
      Inc(FStats.OtherNotifications);
      Continue;
    end;
    if not PublishUri(LParams, LUri) then
    begin
      Inc(FStats.MalformedIgnored);
      Continue;
    end;
    { 当前 URI 且有精确行表 handler → 页控入库（UTF-8 字节精确）；
      异 URI 或无 handler → 零字节 store（只留 LSP 行列，跨文件跳转重算）。 }
    if (LUri = FUri) and Assigned(FOnPublish) then
    begin
      if FOnPublish(LParams) then
        Inc(LApplied);
    end
    else if FStore <> nil then
    begin
      if FStore.ApplyPublishEx(LParams, '', nil) then
        Inc(LApplied);
    end;
  end;
  Inc(FStats.PublishesApplied, LApplied);
  { 达到上限即记一次节流：剩余通知留在队列下一拍消费，不探测、不预取
    （TryTakeNotification 是破坏性取出，预取会丢条并让本拍越过上限）。 }
  if LN >= kLspSessionMaxNotificationsPerTick then
    Inc(FStats.ThrottledTicks);
  Result := LApplied > 0;
end;

{ ── L4b 真实 owner ── }

function SpecFind(const ASpecs: code888.tools.lsp.TLspServerSpecArray;
  const ALanguage: string;
  out ASpec: code888.tools.lsp.TLspServerSpec): Boolean;
var
  LI, LJ: Integer;
begin
  Result := False;
  for LI := 0 to System.High(ASpecs) do
    if ASpecs[LI].Enabled then
      for LJ := 0 to System.High(ASpecs[LI].Languages) do
        if ASpecs[LI].Languages[LJ] = ALanguage then
        begin
          ASpec := ASpecs[LI];
          Exit(True);
        end;
end;

function EditorLspResolveServer(const APath: string;
  const AServersJson: string; out ADecision: TLspServerDecision): Boolean;
var
  LSpecs: code888.tools.lsp.TLspServerSpecArray;
  LSpec: code888.tools.lsp.TLspServerSpec;
  LI: Integer;
  LFound: string;
  LErr: string;
begin
  ADecision.Ok := False;
  ADecision.Language := '';
  ADecision.Exe := '';
  ADecision.Args := nil;
  ADecision.Err := '';
  Result := False;
  if APath = '' then
  begin
    ADecision.Err := 'lsp: empty path';
    Exit;
  end;
  ADecision.Language := code888.tools.lsp.LspLanguageForFile(APath);
  if ADecision.Language = '' then
  begin
    ADecision.Err := 'lsp: unsupported file type';
    Exit;
  end;
  if AServersJson <> '' then
  begin
    if not TryParseLspServers(AServersJson, LSpecs, LErr) then
    begin
      ADecision.Err := 'lsp: bad servers config: ' + LErr;
      Exit;
    end;
  end
  else
    LSpecs := DefaultLspServers;
  if not SpecFind(LSpecs, ADecision.Language, LSpec) then
  begin
    ADecision.Err := 'lsp: no server for language ' + ADecision.Language;
    Exit;
  end;
  for LI := 0 to System.High(LSpec.Candidates) do
  begin
    LFound := LspFindExeWithSuffixes(LSpec.Candidates[LI].Exe, []);
    if LFound <> '' then
    begin
      ADecision.Exe := LFound;
      ADecision.Args := LSpec.Candidates[LI].Args;
      ADecision.Ok := True;
      Exit(True);
    end;
  end;
  ADecision.Err := 'lsp: no server binary for ' + LSpec.Name;
end;

constructor TLspEditorCtl.Create(const ARoot: string;
  AEnabled: Boolean; const AServersJson: string);
begin
  inherited Create;
  FClient := nil;
  FPort := TEditorLspNullPort.Create as IEditorLspPort;
  FEnabled := AEnabled;
  FActive := False;
  FErr := '';
  FRoot := ARoot;
  FServersJson := AServersJson;
  { 构造不起进程：第一个打开的文件到达时才 EnsureForFile（避免消费方
    未就绪时常驻进程）。坏 servers JSON 在决议时给具名 Err。 }
end;

destructor TLspEditorCtl.Destroy;
begin
  Stop;
  FPort := nil;
  inherited Destroy;
end;

function TLspEditorCtl.Port: IEditorLspPort;
begin
  Result := FPort;
end;

function TLspEditorCtl.Enabled: Boolean;
begin
  Result := FEnabled;
end;

procedure TLspEditorCtl.SetEnabled(AValue: Boolean);
begin
  if FEnabled = AValue then
    Exit;
  FEnabled := AValue;
  if not FEnabled then
    Stop;                              { 撤进程 + 回落空端口 + 清 Active }
end;

function TLspEditorCtl.ToggleEnabled: Boolean;
begin
  SetEnabled(not FEnabled);
  Result := FEnabled;
end;

function TLspEditorCtl.Active: Boolean;
begin
  Result := FActive;
end;

function TLspEditorCtl.LastError: string;
begin
  Result := FErr;
end;

function TLspEditorCtl.EnsureForFile(const APath: string): Boolean;
var
  LDecision: TLspServerDecision;
  LFactory: ILspTransportFactory;
  LClient: TLspClient;
  LErr: string;
begin
  Result := False;
  if (not FEnabled) or (APath = '') then
    Exit;
  if not EditorLspResolveServer(APath, FServersJson, LDecision) then
  begin
    FErr := LDecision.Err;
    Exit;                              { 不支持/缺服务器：空端口，不拉进程 }
  end;
  { 审查批次1 medium：**按语言 lazy 起服**（类注释本就如此声称）。
    已起服的服务器若与本次决议的 Language/Exe 不同，先 Stop 再按新决议启动；
    相同则直接复用（保持「同一语言只起一次」）。 }
  if FActive then
  begin
    if (FActiveLang = LDecision.Language) and (FActiveExe = LDecision.Exe) then
    begin
      Result := True;                  { 同语言：复用现有服务器 }
      Exit;
    end;
    Stop;                              { 语言变了：撤旧服再起新服 }
  end;
  LFactory := TLspStdioTransportFactory.Create(LDecision.Exe,
    LDecision.Args, FRoot);
  LClient := TLspClient.Create(LFactory);
  LClient.RootUri := FilePathToUri(FRoot);
  if not LClient.Start(LErr) then
  begin
    FErr := 'lsp: start failed: ' + LErr;
    LClient.Free;
    Exit;
  end;
  FClient := LClient;
  FPort := LspEditorBridgeCreate(FClient);
  FActive := True;
  FActiveLang := LDecision.Language;
  FActiveExe := LDecision.Exe;
  FErr := '';
  Result := True;
end;

function TLspEditorCtl.EnsureAndPort(const APath: string): IEditorLspPort;
begin
  EnsureForFile(APath);
  Result := FPort;
end;

function TLspEditorCtl.InitResultJson: string;
begin
  Result := '';
  if FClient <> nil then
    Result := FClient.InitResultJson;
end;

procedure TLspEditorCtl.Stop;
begin
  FPort := nil;
  if FClient <> nil then
  begin
    FClient.Stop;
    FClient.WaitStopped(5000);
    FClient.Free;
    FClient := nil;
  end;
  FPort := TEditorLspNullPort.Create as IEditorLspPort;
  FActive := False;
  FActiveLang := '';
  FActiveExe := '';
end;

end.
