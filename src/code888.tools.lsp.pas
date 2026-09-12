{**
 * tools/lsp — LSP 感知工具（Wave 3 刀 11）。
 *
 * 单 `Lsp` 工具 + operation 枚举（symbols/workspace_symbols/definition/
 * references/callers/callees）+ 独立 `LspDiagnostics`（`<diagnostics>` 回注块）。
 * stdio JSON-RPC 直连语言服务器（Content-Length 成帧；`ILspTransport` 端口，
 * 实传为子进程管道，测试注入 fake）。5 主流服务器内置 + 候选回退
 * （PATH 探测；40+ 全表后移）+ JSON 配置装载（tools 内校验，不碰 config 模块）。
 *
 * 边界（诚实）：请求为同步阻塞读（服务器活着必回包；退出即 EOF 失败；
 * 无超时——悬挂服务器会卡住 turn，见 CONTRACT）；diagnostics 走
 * `textDocument/diagnostic` 拉取（3.17；不支持的服务器具名失败）；
 * 无 stage/commit 面（只读工具，不写仓）。
 *
 * 对照 opencode lsp 工具（借单工具 + operation 形；拒其 diagnostics 缺位——
 * 本仓独立 `LspDiagnostics` 工具显式回注）。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

unit code888.tools.lsp;

interface

uses
  nextpas.core.base,
  nextpas.core.io.intf,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.process,
  nextpas.core.process.base,
  code888.protocol,
  code888.tools.base;

const
  TOOL_LSP = 'Lsp';
  TOOL_LSPDIAGNOSTICS = 'LspDiagnostics';

  kLspMaxItems = 50;          { 单次结果上限（截断 marker） }
  kLspMaxFileBytes = 1048576; { didOpen 全文上限 1 MiB }
  kLspMaxSkipFrames = 100;     { 非匹配帧跳过上限（防通知洪水） }

type
  TLspOperation = (lopSymbols, lopWorkspaceSymbols, lopDefinition,
    lopReferences, lopCallers, lopCallees);

  TLspCommand = record
    Exe: string;
    Args: TStringArray;
  end;
  TLspCommandArray = array of TLspCommand;

  TLspServerSpec = record
    Name: string;
    Candidates: TLspCommandArray;
    Languages: TStringArray;
    Enabled: Boolean;
  end;
  TLspServerSpecArray = array of TLspServerSpec;

  TLspSymbol = record
    Name: string;
    Kind: Integer;
    Uri: string;
    Line: Integer;      { 1-based 展示 }
    Character: Integer; { 1-based 展示 }
  end;
  TLspSymbolArray = array of TLspSymbol;

  TLspLocation = record
    Uri: string;
    Line: Integer;
    Character: Integer;
  end;
  TLspLocationArray = array of TLspLocation;

  TLspCall = record
    Name: string;
    Uri: string;
    Line: Integer;
    Character: Integer;
  end;
  TLspCallArray = array of TLspCall;

  TLspDiagnostic = record
    Uri: string;
    Line: Integer;
    Character: Integer;
    Severity: Integer; { 1=error 2=warning 3=info 4=hint }
    Message: string;
  end;
  TLspDiagnosticArray = array of TLspDiagnostic;

  { 传输端口（实传=子进程 stdio；测试=fake） }
  ILspTransport = interface
    ['{1F5E8880-0D22-4F18-9B01-C0DE888F0011}']
    function Start(out Err: string): Boolean;
    procedure Stop;
    function IsRunning: Boolean;
    function Request(const AMethod, AParamsJson: string;
      out AResultJson: string; out Err: string): Boolean;
    procedure Notify(const AMethod, AParamsJson: string);
  end;

  TLspTransportFactory = function(const AExe: string;
    const AArgs: TStringArray; const ARoot: string): ILspTransport;

  TLspServerSession = record
    SpecName: string;
    Language: string;
    Root: string;
    Transport: ILspTransport;
    Initialized: Boolean;
  end;

  TLspManager = class
  private
    FSpecs: TLspServerSpecArray;
    FFactory: TLspTransportFactory;
    FServers: array of TLspServerSession;
    function FindSpec(const ALanguage: string;
      out ASpec: TLspServerSpec): Boolean;
    function EnsureServer(const ASpec: TLspServerSpec; const ARoot: string;
      out ASess: TLspServerSession; out Err: string): Boolean;
    function OpenDoc(const ASess: TLspServerSession; const ALang,
      ARoot, APath, AUri: string; out Err: string): Boolean;
  public
    constructor Create(const ASpecs: array of TLspServerSpec;
      AFactory: TLspTransportFactory = nil);
    destructor Destroy; override;
    { 查询（ARoot=逻辑根；APath 相对路径；行列 1-based；AQuery 仅 workspace_symbols） }
    function Query(const ARoot: string; AOp: TLspOperation;
      const APath: string; ALine, ACharacter: Integer; const AQuery: string;
      out AText: string; out Err: string): Boolean;
    { 诊断块（含 `<diagnostics>` 包装；干净返回 `(clean)` 体） }
    function Diagnostics(const ARoot, APath: string; out ABlock: string;
      out Err: string): Boolean;
    procedure Shutdown;
  end;

{ 工具入口（tools.pas 注册；与 Grep 同形：IsPathSafe 定界 + 具名错误） }
function ToolLsp(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
function ToolLspDiagnostics(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;

{ 内置 5 主流 + JSON 配置（tools 内自校验） }
function DefaultLspServers: TLspServerSpecArray;
function TryParseLspServers(const AJson: string;
  out ASpecs: TLspServerSpecArray; out Err: string): Boolean;
function LspServersToJson(const ASpecs: array of TLspServerSpec): string;

{ 纯逻辑（直测；无 IO/进程） }
function LspLanguageForFile(const AFileName: string): string;
function LspOperationFromStr(const S: string; out AOp: TLspOperation): Boolean;
function LspOperationToStr(AOp: TLspOperation): string;
function LspFrameEncode(const ABody: string): string;
function LspFrameDecode(var ABuffer: string; out ABody: string): Boolean;
function LspBuildRequest(AId: Integer; const AMethod,
  AParamsJson: string): string;
function LspBuildNotify(const AMethod, AParamsJson: string): string;
function LspParseResponse(const AFrameBody: string; AId: Integer;
  out AResultJson: string; out Err: string): Boolean;
function LspParseSymbols(const AResultJson: string;
  out ASymbols: TLspSymbolArray): Boolean;
function LspParseLocations(const AResultJson: string;
  out ALocs: TLspLocationArray): Boolean;
function LspParseCalls(const AResultJson: string; AIncoming: Boolean;
  out ACalls: TLspCallArray): Boolean;
function LspParseDiagnostics(const AResultJson: string;
  out ADiags: TLspDiagnosticArray): Boolean;
function LspSeverityToStr(ASeverity: Integer): string;
function FormatLspSymbols(const ASymbols: array of TLspSymbol;
  ATruncated: Boolean): string;
function FormatLspLocations(const ATitle: string;
  const ALocs: array of TLspLocation; ATruncated: Boolean): string;
function FormatLspCalls(const ATitle: string; const ACalls: array of TLspCall;
  ATruncated: Boolean): string;
function FormatDiagnosticsBlock(const ARelPath: string;
  const ADiags: array of TLspDiagnostic): string;
function LspFindExe(const AName: string): string;

{ 默认管理器（懒单例；测试经 SetLspTransportFactory 注入 fake + Reset） }
function GetDefaultLspManager: TLspManager;
procedure SetLspTransportFactory(AFactory: TLspTransportFactory);
procedure ResetDefaultLspManager;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json.builder,
  nextpas.core.path,
  nextpas.core.process.pathresolve,
  nextpas.core.text.conv,
  code888.tools.errors,
  code888.tools.fs;

type
  ELspError = class(ECore);

var
  GLspManager: TLspManager = nil;
  GLspFactory: TLspTransportFactory = nil;

{ ── 纯逻辑 ── }

function LastDelimiter(const ADelims, S: string): Integer;
var
  I: Integer;
begin
  for I := Length(S) downto 1 do
    if Pos(S[I], ADelims) > 0 then
      Exit(I);
  Result := 0;
end;

function LspLanguageForFile(const AFileName: string): string;
var
  Ext: string;
begin
  Ext := ExtractFileName(AFileName);
  if Pos('.', Ext) > 0 then
    Ext := Copy(Ext, LastDelimiter('.', Ext) + 1, MaxInt)
  else
    Ext := '';
  Ext := LowerCase(Ext);
  if Ext = 'py' then Exit('python');
  if (Ext = 'ts') or (Ext = 'tsx') or (Ext = 'js') or (Ext = 'jsx') or
    (Ext = 'mjs') or (Ext = 'cjs') then Exit('typescript');
  if Ext = 'rs' then Exit('rust');
  if Ext = 'go' then Exit('go');
  if (Ext = 'c') or (Ext = 'h') or (Ext = 'hpp') or (Ext = 'cc') or
    (Ext = 'cpp') or (Ext = 'cxx') then Exit('c');
  Result := '';
end;

function LspOperationFromStr(const S: string; out AOp: TLspOperation): Boolean;
begin
  Result := True;
  if S = 'symbols' then AOp := lopSymbols
  else if S = 'workspace_symbols' then AOp := lopWorkspaceSymbols
  else if S = 'definition' then AOp := lopDefinition
  else if S = 'references' then AOp := lopReferences
  else if S = 'callers' then AOp := lopCallers
  else if S = 'callees' then AOp := lopCallees
  else Result := False;
end;

function LspOperationToStr(AOp: TLspOperation): string;
begin
  case AOp of
    lopSymbols: Result := 'symbols';
    lopWorkspaceSymbols: Result := 'workspace_symbols';
    lopDefinition: Result := 'definition';
    lopReferences: Result := 'references';
    lopCallers: Result := 'callers';
    lopCallees: Result := 'callees';
  end;
end;

function LspFrameEncode(const ABody: string): string;
begin
  Result := 'Content-Length: ' + IntToStr(Length(ABody)) + #13#10#13#10 +
    ABody;
end;

function LspFrameDecode(var ABuffer: string; out ABody: string): Boolean;
var
  HdrEnd, I: Integer;
  N: Integer;
  Code: Int64;
  Num: string;
begin
  Result := False;
  ABody := '';
  HdrEnd := Pos(#13#10#13#10, ABuffer);
  if HdrEnd = 0 then
    Exit;
  N := 0;
  { 头只认 Content-Length（大小写不敏感；其余忽略） }
  I := 1;
  while I < HdrEnd do
  begin
    if (I + 14 < HdrEnd) and
      (LowerCase(Copy(ABuffer, I, 15)) = 'content-length:') then
    begin
      Num := '';
      I := I + 15;
      while (I < HdrEnd) and (ABuffer[I] in [' ', #9]) do Inc(I);
      while (I < HdrEnd) and (ABuffer[I] in ['0'..'9']) do
      begin
        Num := Num + ABuffer[I];
        Inc(I);
      end;
      if not TryStrToInt64(Num, Code) then Exit(False);
      { 帧上限 64MB（防恶意 Content-Length；读侧另有 16MB 缓冲帽） }
      if (Code < 0) or (Code > 64 * 1024 * 1024) then
      begin
        Delete(ABuffer, 1, HdrEnd + 3);
        Exit(False);
      end;
      N := Integer(Code);
      Break;
    end;
    while (I < HdrEnd) and (ABuffer[I] <> #10) do Inc(I);
    Inc(I);
  end;
  if N <= 0 then
  begin
    Delete(ABuffer, 1, HdrEnd + 3);
    Exit(False);
  end;
  if Length(ABuffer) < HdrEnd + 3 + N then
    Exit;
  ABody := Copy(ABuffer, HdrEnd + 4, N);
  Delete(ABuffer, 1, HdrEnd + 3 + N);
  Result := True;
end;

function LspBuildRequest(AId: Integer; const AMethod,
  AParamsJson: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('id'); B.Int(AId);
  B.Key('method'); B.Str(AMethod);
  B.Key('params');
  if AParamsJson = '' then
    B.BeginObject
  else
    B.RawJson(AParamsJson);
  if AParamsJson = '' then
    B.EndObject;
  B.EndObject;
  Result := LspFrameEncode(B.ToString);
end;

function LspBuildNotify(const AMethod, AParamsJson: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str('2.0');
  B.Key('method'); B.Str(AMethod);
  B.Key('params');
  if AParamsJson = '' then
    B.BeginObject
  else
    B.RawJson(AParamsJson);
  if AParamsJson = '' then
    B.EndObject;
  B.EndObject;
  Result := LspFrameEncode(B.ToString);
end;

function ViewStr(const V: TJsonValue): string;
begin
  Result := V.AsStr.ToString;
end;

function LspParseResponse(const AFrameBody: string; AId: Integer;
  out AResultJson: string; out Err: string): Boolean;
var
  Doc: IJsonDocument;
  R, E: TJsonValue;
begin
  Result := False;
  AResultJson := '';
  Err := '';
  Doc := JsonParse(AFrameBody);
  if Doc.HasError then
  begin
    Err := 'lsp: bad response json';
    Exit;
  end;
  R := Doc.Root;
  if not R.IsObject then
  begin
    Err := 'lsp: response not object';
    Exit;
  end;
  if R.ObjectHas('id') and (R.ObjectGet('id').AsInt <> AId) then
  begin
    Err := 'lsp: id mismatch';
    Exit;
  end;
  if R.ObjectHas('error') then
  begin
    E := R.ObjectGet('error');
    if E.IsObject and E.ObjectHas('message') then
      Err := 'lsp: ' + ViewStr(E.ObjectGet('message'))
    else
      Err := 'lsp: unknown error';
    Exit;
  end;
  if not R.ObjectHas('result') then
  begin
    Err := 'lsp: no result';
    Exit;
  end;
  AResultJson := JsonStringify(R.ObjectGet('result'));
  Result := True;
end;

function LspPosLine(const P: TJsonValue): Integer;
begin
  if P.IsObject and P.ObjectHas('line') then
    Result := Integer(P.ObjectGet('line').AsInt) + 1
  else
    Result := 1;
end;

function LspPosChar(const P: TJsonValue): Integer;
begin
  if P.IsObject and P.ObjectHas('character') then
    Result := Integer(P.ObjectGet('character').AsInt) + 1
  else
    Result := 1;
end;

procedure LspRangePos(const R: TJsonValue; out ALine, AChar: Integer);
var
  S: TJsonValue;
begin
  ALine := 1;
  AChar := 1;
  if not R.IsObject or not R.ObjectHas('start') then
    Exit;
  S := R.ObjectGet('start');
  ALine := LspPosLine(S);
  AChar := LspPosChar(S);
end;

function UriToRel(const AUri: string): string;
begin
  if Copy(AUri, 1, 7) = 'file://' then
    Result := Copy(AUri, 8, MaxInt)
  else
    Result := AUri;
end;

procedure AppendSymbol(var AOut: TLspSymbolArray; const AName: string;
  AKind: Integer; const AUri: string; ALine, AChar: Integer);
var
  N: Integer;
begin
  if Length(AOut) >= kLspMaxItems then
    Exit;
  N := Length(AOut);
  SetLength(AOut, N + 1);
  AOut[N].Name := AName;
  AOut[N].Kind := AKind;
  AOut[N].Uri := AUri;
  AOut[N].Line := ALine;
  AOut[N].Character := AChar;
end;

procedure CollectDocSymbols(const Arr: TJsonValue; const APrefix: string;
  var AOut: TLspSymbolArray);
var
  N, K: UInt32;
  Item, Sel, Loc: TJsonValue;
  Nm: string;
  Kd, Ln, Ch: Integer;
  Uri: string;
begin
  if not Arr.IsArray then
    Exit;
  N := Arr.ArrayLen;
  for K := 1 to N do
  begin
    Item := Arr.ArrayGet(K - 1);
    if not Item.IsObject then
      Continue;
    Nm := '';
    Kd := 0;
    if Item.ObjectHas('name') then
      Nm := ViewStr(Item.ObjectGet('name'));
    if Item.ObjectHas('kind') then
      Kd := Integer(Item.ObjectGet('kind').AsInt);
    if APrefix <> '' then
      Nm := APrefix + '.' + Nm;
    { DocumentSymbol 形：selectionRange + children }
    if Item.ObjectHas('selectionRange') then
    begin
      Sel := Item.ObjectGet('selectionRange');
      LspRangePos(Sel, Ln, Ch);
      AppendSymbol(AOut, Nm, Kd, '', Ln, Ch);
      if Item.ObjectHas('children') then
        CollectDocSymbols(Item.ObjectGet('children'), Nm, AOut);
    end
    { SymbolInformation 形：location 直挂 }
    else if Item.ObjectHas('location') then
    begin
      Loc := Item.ObjectGet('location');
      Uri := '';
      Ln := 1;
      Ch := 1;
      if Loc.IsObject then
      begin
        if Loc.ObjectHas('uri') then
          Uri := ViewStr(Loc.ObjectGet('uri'));
        if Loc.ObjectHas('range') then
          LspRangePos(Loc.ObjectGet('range'), Ln, Ch);
      end;
      AppendSymbol(AOut, Nm, Kd, Uri, Ln, Ch);
    end;
    if Length(AOut) >= kLspMaxItems then
      Exit;
  end;
end;

function LspParseSymbols(const AResultJson: string;
  out ASymbols: TLspSymbolArray): Boolean;
var
  Doc: IJsonDocument;
begin
  Result := False;
  SetLength(ASymbols, 0);
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  if Doc.Root.IsArray then
    CollectDocSymbols(Doc.Root, '', ASymbols)
  else if Doc.Root.IsObject and Doc.Root.ObjectHas('result') then
    CollectDocSymbols(Doc.Root.ObjectGet('result'), '', ASymbols);
  Result := True;
end;

procedure AppendLoc(var AOut: TLspLocationArray; const AUri: string;
  ALine, AChar: Integer);
var
  N: Integer;
begin
  if Length(AOut) >= kLspMaxItems then
    Exit;
  N := Length(AOut);
  SetLength(AOut, N + 1);
  AOut[N].Uri := AUri;
  AOut[N].Line := ALine;
  AOut[N].Character := AChar;
end;

procedure CollectLoc(const V: TJsonValue; var AOut: TLspLocationArray);
var
  N, K: UInt32;
  Uri: string;
  Ln, Ch: Integer;
begin
  if V.IsArray then
  begin
    N := V.ArrayLen;
    for K := 1 to N do
    begin
      CollectLoc(V.ArrayGet(K - 1), AOut);
      if Length(AOut) >= kLspMaxItems then
        Exit;
    end;
    Exit;
  end;
  if not V.IsObject then
    Exit;
  { Location 形 vs LocationLink 形（targetUri/targetRange） }
  if V.ObjectHas('targetUri') then
  begin
    Uri := ViewStr(V.ObjectGet('targetUri'));
    Ln := 1;
    Ch := 1;
    if V.ObjectHas('targetRange') then
      LspRangePos(V.ObjectGet('targetRange'), Ln, Ch);
    AppendLoc(AOut, Uri, Ln, Ch);
  end
  else if V.ObjectHas('uri') then
  begin
    Uri := ViewStr(V.ObjectGet('uri'));
    Ln := 1;
    Ch := 1;
    if V.ObjectHas('range') then
      LspRangePos(V.ObjectGet('range'), Ln, Ch);
    AppendLoc(AOut, Uri, Ln, Ch);
  end;
end;

function LspParseLocations(const AResultJson: string;
  out ALocs: TLspLocationArray): Boolean;
var
  Doc: IJsonDocument;
begin
  Result := False;
  SetLength(ALocs, 0);
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  if Doc.Root.IsObject and Doc.Root.ObjectHas('result') then
    CollectLoc(Doc.Root.ObjectGet('result'), ALocs)
  else
    CollectLoc(Doc.Root, ALocs);
  Result := True;
end;

procedure AppendCall(var AOut: TLspCallArray; const AName, AUri: string;
  ALine, AChar: Integer);
var
  N: Integer;
begin
  if Length(AOut) >= kLspMaxItems then
    Exit;
  N := Length(AOut);
  SetLength(AOut, N + 1);
  AOut[N].Name := AName;
  AOut[N].Uri := AUri;
  AOut[N].Line := ALine;
  AOut[N].Character := AChar;
end;

procedure CollectCallItem(const V: TJsonValue; var AOut: TLspCallArray);
var
  Nm, Uri: string;
  Ln, Ch: Integer;
begin
  if not V.IsObject then
    Exit;
  Nm := '';
  Uri := '';
  Ln := 1;
  Ch := 1;
  if V.ObjectHas('name') then
    Nm := ViewStr(V.ObjectGet('name'));
  if V.ObjectHas('uri') then
    Uri := ViewStr(V.ObjectGet('uri'));
  if V.ObjectHas('range') then
    LspRangePos(V.ObjectGet('range'), Ln, Ch)
  else if V.ObjectHas('selectionRange') then
    LspRangePos(V.ObjectGet('selectionRange'), Ln, Ch);
  AppendCall(AOut, Nm, Uri, Ln, Ch);
end;

function LspParseCalls(const AResultJson: string; AIncoming: Boolean;
  out ACalls: TLspCallArray): Boolean;
var
  Doc: IJsonDocument;
  Arr, Item: TJsonValue;
  N, K: UInt32;
begin
  Result := False;
  SetLength(ACalls, 0);
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  if Doc.Root.IsObject and Doc.Root.ObjectHas('result') then
    Arr := Doc.Root.ObjectGet('result')
  else
    Arr := Doc.Root;
  if not Arr.IsArray then
    Exit(True);
  N := Arr.ArrayLen;
  for K := 1 to N do
  begin
    Item := Arr.ArrayGet(K - 1);
    if not Item.IsObject then
      Continue;
    if AIncoming then
    begin
      if Item.ObjectHas('from') then
        CollectCallItem(Item.ObjectGet('from'), ACalls);
    end
    else
    begin
      if Item.ObjectHas('to') then
        CollectCallItem(Item.ObjectGet('to'), ACalls);
    end;
    if Length(ACalls) >= kLspMaxItems then
      Break;
  end;
  { 退化：prepare 结果直接是 item（无 from/to 包装） }
  if (Length(ACalls) = 0) and (N > 0) then
  begin
    for K := 1 to N do
    begin
      CollectCallItem(Arr.ArrayGet(K - 1), ACalls);
      if Length(ACalls) >= kLspMaxItems then
        Break;
    end;
    { 无 name 的裸 Location 不计入（prepare 恒带 name；全空则清空） }
    N := 0;
    for K := 1 to UInt32(Length(ACalls)) do
      if ACalls[K - 1].Name <> '' then
      begin
        ACalls[N] := ACalls[K - 1];
        Inc(N);
      end;
    SetLength(ACalls, N);
  end;
  Result := True;
end;

function LspParseDiagnostics(const AResultJson: string;
  out ADiags: TLspDiagnosticArray): Boolean;
var
  Doc: IJsonDocument;
  Arr, Item, Rng: TJsonValue;
  N, K, M: UInt32;
  D: TLspDiagnostic;
begin
  Result := False;
  SetLength(ADiags, 0);
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
    Exit;
  if Doc.Root.IsObject and Doc.Root.ObjectHas('result') then
    Arr := Doc.Root.ObjectGet('result')
  else
    Arr := Doc.Root;
  { 拉取形 items 数组与直数组双形 }
  if Arr.IsObject and Arr.ObjectHas('items') then
    Arr := Arr.ObjectGet('items');
  if Arr.IsNull then
    Exit(True);
  if not Arr.IsArray then
    Exit(False);
  N := Arr.ArrayLen;
  for K := 1 to N do
  begin
    Item := Arr.ArrayGet(K - 1);
    if not Item.IsObject then
      Continue;
    D.Uri := '';
    D.Line := 1;
    D.Character := 1;
    D.Severity := 3;
    D.Message := '';
    if Item.ObjectHas('range') then
    begin
      Rng := Item.ObjectGet('range');
      LspRangePos(Rng, D.Line, D.Character);
    end;
    if Item.ObjectHas('severity') then
      D.Severity := Integer(Item.ObjectGet('severity').AsInt);
    if Item.ObjectHas('message') then
      D.Message := ViewStr(Item.ObjectGet('message'));
    M := Length(ADiags);
    if M >= kLspMaxItems then
      Break;
    SetLength(ADiags, M + 1);
    ADiags[M] := D;
  end;
  Result := True;
end;

function LspSeverityToStr(ASeverity: Integer): string;
begin
  case ASeverity of
    1: Result := 'error';
    2: Result := 'warning';
    4: Result := 'hint';
  else
    Result := 'info';
  end;
end;

function FormatLspSymbols(const ASymbols: array of TLspSymbol;
  ATruncated: Boolean): string;
var
  I: Integer;
  S: string;
begin
  S := '';
  for I := 0 to High(ASymbols) do
  begin
    if S <> '' then
      S := S + #10;
    S := S + ASymbols[I].Name;
    if ASymbols[I].Uri <> '' then
      S := S + '  ' + UriToRel(ASymbols[I].Uri) + ':' +
        IntToStr(ASymbols[I].Line) + ':' + IntToStr(ASymbols[I].Character)
    else if ASymbols[I].Line > 0 then
      S := S + '  :' + IntToStr(ASymbols[I].Line);
  end;
  if ATruncated then
  begin
    if S <> '' then
      S := S + #10;
    S := S + '...[truncated: symbol cap reached]';
  end;
  if S = '' then
    S := '(no symbols)';
  Result := S;
end;

function FormatLspLocations(const ATitle: string;
  const ALocs: array of TLspLocation; ATruncated: Boolean): string;
var
  I: Integer;
  S: string;
begin
  S := '';
  for I := 0 to High(ALocs) do
  begin
    if S <> '' then
      S := S + #10;
    S := S + UriToRel(ALocs[I].Uri) + ':' + IntToStr(ALocs[I].Line) + ':' +
      IntToStr(ALocs[I].Character);
  end;
  if ATruncated then
  begin
    if S <> '' then
      S := S + #10;
    S := S + '...[truncated: result cap reached]';
  end;
  if S = '' then
    S := '(no ' + ATitle + ')';
  Result := S;
end;

function FormatLspCalls(const ATitle: string; const ACalls: array of TLspCall;
  ATruncated: Boolean): string;
var
  I: Integer;
  S: string;
begin
  S := '';
  for I := 0 to High(ACalls) do
  begin
    if S <> '' then
      S := S + #10;
    S := S + ACalls[I].Name + '  ' + UriToRel(ACalls[I].Uri) + ':' +
      IntToStr(ACalls[I].Line) + ':' + IntToStr(ACalls[I].Character);
  end;
  if ATruncated then
  begin
    if S <> '' then
      S := S + #10;
    S := S + '...[truncated: result cap reached]';
  end;
  if S = '' then
    S := '(no ' + ATitle + ')';
  Result := S;
end;

function FormatDiagnosticsBlock(const ARelPath: string;
  const ADiags: array of TLspDiagnostic): string;
var
  I: Integer;
  S: string;
begin
  S := '<diagnostics path="' + ARelPath + '">' + #10;
  for I := 0 to High(ADiags) do
    S := S + ARelPath + ':' + IntToStr(ADiags[I].Line) + ':' +
      IntToStr(ADiags[I].Character) + ' [' +
      LspSeverityToStr(ADiags[I].Severity) + '] ' + ADiags[I].Message + #10;
  if Length(ADiags) = 0 then
    S := S + '(clean)' + #10;
  Result := S + '</diagnostics>';
end;

function LspFindExe(const AName: string): string;
var
  PathEnv, Dir, Cand: string;
  I, J: Integer;
begin
  Result := '';
  if AName = '' then
    Exit;
  if CommandPathHasDirectoryPart(AName) then
  begin
    if Exists(AName) then
      Result := AName;
    Exit;
  end;
  PathEnv := GetEnv('PATH');
  I := 1;
  while I <= Length(PathEnv) + 1 do
  begin
    J := I;
    while (J <= Length(PathEnv)) and (PathEnv[J] <> ':') and
      (PathEnv[J] <> ';') do
      Inc(J);
    Dir := Copy(PathEnv, I, J - I);
    I := J + 1;
    if Dir = '' then
      Continue;
    Cand := PathJoin2(Dir, AName);
    if Exists(Cand) then
      Exit(Cand);
  end;
end;

{ ── 内置服务器表（5 主流；40+ 全表后移） ── }

function LspCmd(const AExe: string; const AArgs: array of string): TLspCommand;
var
  I: Integer;
begin
  Result.Exe := '';
  SetLength(Result.Args, 0);
  Result.Exe := AExe;
  SetLength(Result.Args, Length(AArgs));
  for I := 0 to High(AArgs) do
    Result.Args[I] := AArgs[I];
end;

function LspSpec(const AName: string; const ACands: array of TLspCommand;
  const ALangs: array of string): TLspServerSpec;
var
  I: Integer;
begin
  Result.Name := AName;
  SetLength(Result.Candidates, Length(ACands));
  for I := 0 to High(ACands) do
    Result.Candidates[I] := ACands[I];
  SetLength(Result.Languages, Length(ALangs));
  for I := 0 to High(ALangs) do
    Result.Languages[I] := ALangs[I];
  Result.Enabled := True;
end;

function DefaultLspServers: TLspServerSpecArray;
begin
  Result := nil;
  SetLength(Result, 5);
  Result[0] := LspSpec('python',
    [LspCmd('pylsp', []), LspCmd('pyright-langserver', ['--stdio'])],
    ['python']);
  Result[1] := LspSpec('typescript',
    [LspCmd('typescript-language-server', ['--stdio'])],
    ['typescript', 'javascript']);
  Result[2] := LspSpec('rust', [LspCmd('rust-analyzer', [])], ['rust']);
  Result[3] := LspSpec('go', [LspCmd('gopls', [])], ['go']);
  Result[4] := LspSpec('clangd', [LspCmd('clangd', [])], ['c', 'cpp']);
end;

function TryParseLspServers(const AJson: string;
  out ASpecs: TLspServerSpecArray; out Err: string): Boolean;
var
  Doc: IJsonDocument;
  R, Arr, Item, Cands, C, AL, L: TJsonValue;
  N, K, CN, CI, LN, LI: UInt32;
  Spec: TLspServerSpec;
  Cmd: TLspCommand;
  M: UInt32;
begin
  Result := False;
  SetLength(ASpecs, 0);
  Err := '';
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    Err := 'lsp: bad servers json';
    Exit;
  end;
  R := Doc.Root;
  if not R.IsObject or not R.ObjectHas('servers') then
  begin
    Err := 'lsp: missing servers array';
    Exit;
  end;
  Arr := R.ObjectGet('servers');
  if not Arr.IsArray then
  begin
    Err := 'lsp: servers not array';
    Exit;
  end;
  N := Arr.ArrayLen;
  for K := 1 to N do
  begin
    Item := Arr.ArrayGet(K - 1);
    if not Item.IsObject then
    begin
      Err := 'lsp: server entry not object';
      Exit;
    end;
    if not Item.ObjectHas('name') or not Item.ObjectHas('command') then
    begin
      Err := 'lsp: server needs name+command';
      Exit;
    end;
    Spec.Name := ViewStr(Item.ObjectGet('name'));
    if Spec.Name = '' then
    begin
      Err := 'lsp: empty server name';
      Exit;
    end;
    SetLength(Spec.Candidates, 1);
    Cmd.Exe := ViewStr(Item.ObjectGet('command'));
    SetLength(Cmd.Args, 0);
    if Item.ObjectHas('args') then
    begin
      C := Item.ObjectGet('args');
      if not C.IsArray then
      begin
        Err := 'lsp: args not array';
        Exit;
      end;
      CN := C.ArrayLen;
      for CI := 1 to CN do
      begin
        SetLength(Cmd.Args, Length(Cmd.Args) + 1);
        Cmd.Args[High(Cmd.Args)] := ViewStr(C.ArrayGet(CI - 1));
      end;
    end;
    if Cmd.Exe = '' then
    begin
      Err := 'lsp: empty command';
      Exit;
    end;
    Spec.Candidates[0] := Cmd;
    { 候选回退链（可选） }
    if Item.ObjectHas('fallbacks') then
    begin
      Cands := Item.ObjectGet('fallbacks');
      if not Cands.IsArray then
      begin
        Err := 'lsp: fallbacks not array';
        Exit;
      end;
      CN := Cands.ArrayLen;
      for CI := 1 to CN do
      begin
        C := Cands.ArrayGet(CI - 1);
        if not C.IsObject or not C.ObjectHas('command') then
        begin
          Err := 'lsp: fallback needs command';
          Exit;
        end;
        Cmd.Exe := ViewStr(C.ObjectGet('command'));
        SetLength(Cmd.Args, 0);
        if C.ObjectHas('args') then
        begin
          AL := C.ObjectGet('args');
          if not AL.IsArray then
          begin
            Err := 'lsp: fallback args not array';
            Exit;
          end;
          LN := AL.ArrayLen;
          for LI := 1 to LN do
          begin
            SetLength(Cmd.Args, Length(Cmd.Args) + 1);
            Cmd.Args[High(Cmd.Args)] := ViewStr(AL.ArrayGet(LI - 1));
          end;
        end;
        M := Length(Spec.Candidates);
        SetLength(Spec.Candidates, M + 1);
        Spec.Candidates[M] := Cmd;
      end;
    end;
    if not Item.ObjectHas('languages') then
    begin
      Err := 'lsp: server needs languages';
      Exit;
    end;
    AL := Item.ObjectGet('languages');
    if not AL.IsArray or (AL.ArrayLen = 0) then
    begin
      Err := 'lsp: languages empty';
      Exit;
    end;
    LN := AL.ArrayLen;
    SetLength(Spec.Languages, 0);
    for LI := 1 to LN do
    begin
      L := AL.ArrayGet(LI - 1);
      M := Length(Spec.Languages);
      SetLength(Spec.Languages, M + 1);
      Spec.Languages[M] := ViewStr(L);
    end;
    Spec.Enabled := True;
    if Item.ObjectHas('enabled') then
      Spec.Enabled := Item.ObjectGet('enabled').AsBool;
    M := Length(ASpecs);
    SetLength(ASpecs, M + 1);
    ASpecs[M] := Spec;
  end;
  Result := True;
end;

function LspServersToJson(const ASpecs: array of TLspServerSpec): string;
var
  B: IJsonBuilder;
  I, J, K: Integer;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('servers');
  B.BeginArray;
  for I := 0 to High(ASpecs) do
  begin
    B.BeginObject;
    B.Key('name'); B.Str(ASpecs[I].Name);
    B.Key('command'); B.Str(ASpecs[I].Candidates[0].Exe);
    B.Key('args');
    B.BeginArray;
    if Length(ASpecs[I].Candidates) > 0 then
      for J := 0 to High(ASpecs[I].Candidates[0].Args) do
        B.Str(ASpecs[I].Candidates[0].Args[J]);
    B.EndArray;
    B.Key('languages');
    B.BeginArray;
    for J := 0 to High(ASpecs[I].Languages) do
      B.Str(ASpecs[I].Languages[J]);
    B.EndArray;
    B.Key('enabled'); B.Bool(ASpecs[I].Enabled);
    if Length(ASpecs[I].Candidates) > 1 then
    begin
      B.Key('fallbacks');
      B.BeginArray;
      for K := 1 to High(ASpecs[I].Candidates) do
      begin
        B.BeginObject;
        B.Key('command'); B.Str(ASpecs[I].Candidates[K].Exe);
        B.Key('args');
        B.BeginArray;
        for J := 0 to High(ASpecs[I].Candidates[K].Args) do
          B.Str(ASpecs[I].Candidates[K].Args[J]);
        B.EndArray;
        B.EndObject;
      end;
      B.EndArray;
    end;
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

{ ── stdio 传输 ── }

type
  TStdioLspTransport = class(TInterfacedObject, ILspTransport)
  private
    FExe: string;
    FArgs: TStringArray;
    FRoot: string;
    FChild: IChild;
    FWriter: IWriter;
    FReader: IReader;
    FNextId: Integer;
    FBuffer: string;
    function EnsureIO(out Err: string): Boolean;
    function ReadFrame(out ABody: string; out Err: string): Boolean;
  public
    constructor Create(const AExe: string; const AArgs: TStringArray;
      const ARoot: string);
    function Start(out Err: string): Boolean;
    procedure Stop;
    function IsRunning: Boolean;
    function Request(const AMethod, AParamsJson: string;
      out AResultJson: string; out Err: string): Boolean;
    procedure Notify(const AMethod, AParamsJson: string);
  end;

constructor TStdioLspTransport.Create(const AExe: string;
  const AArgs: TStringArray; const ARoot: string);
var
  I: Integer;
begin
  inherited Create;
  FExe := AExe;
  SetLength(FArgs, Length(AArgs));
  for I := 0 to High(AArgs) do
    FArgs[I] := AArgs[I];
  FRoot := ARoot;
  FNextId := 0;
  FBuffer := '';
end;

function TStdioLspTransport.EnsureIO(out Err: string): Boolean;
begin
  Result := False;
  Err := '';
  if (FWriter = nil) or (FReader = nil) then
  begin
    Err := 'lsp: transport not started';
    Exit;
  end;
  Result := True;
end;

procedure WriteAll(AWriter: IWriter; const S: string);
var
  Done, N: SizeUInt;
begin
  Done := 0;
  while Done < SizeUInt(Length(S)) do
  begin
    N := AWriter.Write(S[Done + 1], SizeUInt(Length(S)) - Done);
    if N = 0 then
      raise ELspError.Create('lsp: stdin write failed');
    Done := Done + N;
  end;
end;

function TStdioLspTransport.Start(out Err: string): Boolean;
var
  Cmd: ICommand;
begin
  Result := False;
  Err := '';
  try
    Cmd := Command(FExe);
    Cmd.Args(FArgs);
    if FRoot <> '' then
      Cmd.Dir(FRoot);
    Cmd.Stdin(stPiped);
    Cmd.Stdout(stPiped);
    Cmd.Stderr(stNull);
    FChild := Cmd.Spawn;
    FWriter := FChild.TakeStdin;
    FReader := FChild.TakeStdout;
  except
    on E: Exception do
    begin
      Err := 'lsp: spawn failed: ' + E.Message;
      Stop;
      Exit;
    end;
  end;
  Result := True;
end;

procedure TStdioLspTransport.Stop;
begin
  try
    if FChild <> nil then
      FChild.Kill;
  except
  end;
  FChild := nil;
  FWriter := nil;
  FReader := nil;
  FBuffer := '';
end;

function TStdioLspTransport.IsRunning: Boolean;
var
  Out_: TProcessOutput;
begin
  if FChild = nil then
    Exit(False);
  try
    Result := not FChild.TryWait(Out_);
  except
    Result := False;
  end;
end;

function TStdioLspTransport.ReadFrame(out ABody: string;
  out Err: string): Boolean;
var
  Chunk: array[0..8191] of AnsiChar;
  N: SizeUInt;
  Part: string;
begin
  Result := False;
  ABody := '';
  Err := '';
  if not EnsureIO(Err) then
    Exit;
  while not LspFrameDecode(FBuffer, ABody) do
  begin
    try
      N := FReader.Read(Chunk[0], SizeOf(Chunk));
    except
      on E: Exception do
      begin
        Err := 'lsp: stdout read failed: ' + E.Message;
        Exit;
      end;
    end;
    if N = 0 then
    begin
      Err := 'lsp: server closed stdout';
      Exit;
    end;
    SetLength(Part, N);
    Move(Chunk[0], Part[1], N);
    FBuffer := FBuffer + Part;
    if Length(FBuffer) > 16 * 1024 * 1024 then
    begin
      Err := 'lsp: frame too large';
      Exit;
    end;
  end;
  Result := True;
end;

function TStdioLspTransport.Request(const AMethod, AParamsJson: string;
  out AResultJson: string; out Err: string): Boolean;
var
  Id, Skipped: Integer;
  Body, ResJson: string;
  Doc: IJsonDocument;
  R: TJsonValue;
  HasId: Boolean;
begin
  Result := False;
  AResultJson := '';
  Err := '';
  if not EnsureIO(Err) then
    Exit;
  Inc(FNextId);
  Id := FNextId;
  try
    WriteAll(FWriter, LspBuildRequest(Id, AMethod, AParamsJson));
  except
    on E: Exception do
    begin
      Err := 'lsp: request write failed: ' + E.Message;
      Exit;
    end;
  end;
  { 通知与服务器端请求跳过；id 匹配即回包 }
  Skipped := 0;
  while Skipped <= kLspMaxSkipFrames do
  begin
    if not ReadFrame(Body, Err) then
      Exit(False);
    Doc := JsonParse(Body);
    if Doc.HasError then
    begin
      Inc(Skipped);
      Continue;
    end;
    R := Doc.Root;
    HasId := R.IsObject and R.ObjectHas('id');
    if HasId and (R.ObjectGet('id').AsInt = Id) then
      Break;
    Inc(Skipped);
  end;
  if Skipped > kLspMaxSkipFrames then
  begin
    Err := 'lsp: response not found (notification flood?)';
    Exit;
  end;
  if not LspParseResponse(Body, Id, ResJson, Err) then
    Exit(False);
  AResultJson := ResJson;
  Result := True;
end;

procedure TStdioLspTransport.Notify(const AMethod, AParamsJson: string);
var
  Err: string;
begin
  if not EnsureIO(Err) then
    Exit;
  try
    WriteAll(FWriter, LspBuildNotify(AMethod, AParamsJson));
  except
  end;
end;

{ ── 管理器 ── }

function DefaultLspFactory(const AExe: string; const AArgs: TStringArray;
  const ARoot: string): ILspTransport;
begin
  Result := TStdioLspTransport.Create(AExe, AArgs, ARoot);
end;

constructor TLspManager.Create(const ASpecs: array of TLspServerSpec;
  AFactory: TLspTransportFactory = nil);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FSpecs, Length(ASpecs));
  for I := 0 to High(ASpecs) do
    FSpecs[I] := ASpecs[I];
  FFactory := AFactory;
  if not Assigned(FFactory) then
    FFactory := @DefaultLspFactory;
  if Assigned(GLspFactory) then
    FFactory := GLspFactory;
  SetLength(FServers, 0);
end;

destructor TLspManager.Destroy;
begin
  Shutdown;
  inherited Destroy;
end;

procedure TLspManager.Shutdown;
var
  I: Integer;
begin
  for I := 0 to High(FServers) do
    if FServers[I].Transport <> nil then
      try
        FServers[I].Transport.Stop;
      except
      end;
  SetLength(FServers, 0);
end;

function TLspManager.FindSpec(const ALanguage: string;
  out ASpec: TLspServerSpec): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  for I := 0 to High(FSpecs) do
  begin
    if not FSpecs[I].Enabled then
      Continue;
    for J := 0 to High(FSpecs[I].Languages) do
      if FSpecs[I].Languages[J] = ALanguage then
      begin
        ASpec := FSpecs[I];
        Exit(True);
      end;
  end;
end;

function TLspManager.EnsureServer(const ASpec: TLspServerSpec;
  const ARoot: string; out ASess: TLspServerSession; out Err: string): Boolean;
var
  I: Integer;
  Exe, InitParams, ResJson: string;
  Cmd: TLspCommand;
  Found: Boolean;
begin
  Result := False;
  Err := '';
  for I := 0 to High(FServers) do
    if (FServers[I].SpecName = ASpec.Name) and (FServers[I].Root = ARoot) and
      (FServers[I].Transport <> nil) and FServers[I].Transport.IsRunning then
    begin
      ASess := FServers[I];
      Exit(True);
    end;
  { 候选回退：首个 PATH 可达即用（测试注入 factory 时跳过探测，
    首候选直传 fake） }
  Found := False;
  if Assigned(GLspFactory) then
  begin
    if Length(ASpec.Candidates) = 0 then
    begin
      Err := 'lsp: no candidates for ' + ASpec.Name;
      Exit;
    end;
    Cmd := ASpec.Candidates[0];
    Found := True;
  end
  else
  for I := 0 to High(ASpec.Candidates) do
  begin
    Exe := LspFindExe(ASpec.Candidates[I].Exe);
    if Exe <> '' then
    begin
      Cmd := ASpec.Candidates[I];
      Cmd.Exe := Exe;
      Found := True;
      Break;
    end;
  end;
  if not Found then
  begin
    Err := 'lsp: no server binary for ' + ASpec.Name;
    Exit;
  end;
  SetLength(FServers, Length(FServers) + 1);
  ASess.SpecName := ASpec.Name;
  ASess.Language := '';
  ASess.Root := ARoot;
  ASess.Transport := FFactory(Cmd.Exe, Cmd.Args, ARoot);
  ASess.Initialized := False;
  if not ASess.Transport.Start(Err) then
  begin
    SetLength(FServers, Length(FServers) - 1);
    Exit(False);
  end;
  InitParams := '{"processId":null,"rootUri":"file://' + ARoot +
    '","capabilities":{},"workspaceFolders":[{"uri":"file://' + ARoot +
    '","name":"root"}]}';
  if not ASess.Transport.Request('initialize', InitParams, ResJson, Err) then
  begin
    ASess.Transport.Stop;
    SetLength(FServers, Length(FServers) - 1);
    Exit(False);
  end;
  ASess.Transport.Notify('initialized', '{}');
  ASess.Initialized := True;
  FServers[High(FServers)] := ASess;
  Result := True;
end;

function JsonQuote(const S: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(SizeUInt(Length(S)) + 8);
  B.Str(S);
  Result := B.ToString;
end;

{ 文档操作先 didOpen（服务器只对打开文档给数据；读失败具名） }
function TLspManager.OpenDoc(const ASess: TLspServerSession; const ALang,
  ARoot, APath, AUri: string; out Err: string): Boolean;
var
  Size: Int64;
  DocText: string;
begin
  Result := False;
  Err := '';
  try
    Size := FileSize(UriToRel(AUri));
  except
    Size := kLspMaxFileBytes + 1;
  end;
  if Size > kLspMaxFileBytes then
  begin
    Err := 'lsp: file too large';
    Exit;
  end;
  try
    DocText := ReadFileText(UriToRel(AUri));
  except
    on E: Exception do
    begin
      Err := 'lsp: read failed: ' + E.Message;
      Exit;
    end;
  end;
  ASess.Transport.Notify('textDocument/didOpen',
    '{"textDocument":{"uri":"' + AUri + '","languageId":"' + ALang +
    '","version":1,"text":' + JsonQuote(DocText) + '}}');
  Result := True;
end;

function LspUriFor(const ARoot, ARel: string): string;
var
  Abs: string;
begin
  if (Copy(ARel, 1, 7) = 'file://') or
    ((Length(ARel) > 0) and (ARel[1] = '/')) then
    Abs := ARel
  else
    Abs := PathJoin2(ARoot, ARel);
  Result := 'file://' + Abs;
end;

function TLspManager.Query(const ARoot: string; AOp: TLspOperation;
  const APath: string; ALine, ACharacter: Integer; const AQuery: string;
  out AText: string; out Err: string): Boolean;
var
  Lang, Uri, Method, Params, ResJson, Text: string;
  Spec: TLspServerSpec;
  Sess: TLspServerSession;
  Syms: TLspSymbolArray;
  Locs: TLspLocationArray;
  Calls: TLspCallArray;
  Trunc: Boolean;
  B: IJsonBuilder;
begin
  Result := False;
  AText := '';
  Err := '';
  Lang := LspLanguageForFile(APath);
  if Lang = '' then
  begin
    Err := 'lsp: unsupported file type';
    Exit;
  end;
  if not FindSpec(Lang, Spec) then
  begin
    Err := 'lsp: no server for language ' + Lang;
    Exit;
  end;
  if not EnsureServer(Spec, ARoot, Sess, Err) then
    Exit;
  Uri := LspUriFor(ARoot, APath);
  if (AOp <> lopWorkspaceSymbols) and
    not OpenDoc(Sess, Lang, ARoot, APath, Uri, Err) then
    Exit;
  case AOp of
    lopSymbols:
    begin
      Method := 'textDocument/documentSymbol';
      Params := '{"textDocument":{"uri":"' + Uri + '"}}';
    end;
    lopWorkspaceSymbols:
    begin
      Method := 'workspace/symbol';
      Params := '{"query":"' + AQuery + '"}';
    end;
    lopDefinition:
    begin
      Method := 'textDocument/definition';
      Params := '{"textDocument":{"uri":"' + Uri +
        '"},"position":{"line":' + IntToStr(ALine - 1) + ',"character":' +
        IntToStr(ACharacter - 1) + '}}';
    end;
    lopReferences:
    begin
      Method := 'textDocument/references';
      Params := '{"textDocument":{"uri":"' + Uri +
        '"},"position":{"line":' + IntToStr(ALine - 1) + ',"character":' +
        IntToStr(ACharacter - 1) + '},"context":{"includeDeclaration":true}}';
    end;
    lopCallers, lopCallees:
    begin
      { prepare 先行：取层级锚点再查来去 }
      Params := '{"textDocument":{"uri":"' + Uri +
        '"},"position":{"line":' + IntToStr(ALine - 1) + ',"character":' +
        IntToStr(ACharacter - 1) + '}}';
      if not Sess.Transport.Request('textDocument/prepareCallHierarchy',
        Params, ResJson, Err) then
        Exit;
      if not LspParseCalls(ResJson, True, Calls) or (Length(Calls) = 0) then
      begin
        Err := 'lsp: no call hierarchy item here';
        Exit;
      end;
      B := JsonBuilder(128);
      B.BeginObject;
      B.Key('item');
      B.RawJson('{"name":"' + Calls[0].Name + '","uri":"' + Calls[0].Uri +
        '","range":{"start":{"line":' + IntToStr(Calls[0].Line - 1) +
        ',"character":' + IntToStr(Calls[0].Character - 1) +
        '},"end":{"line":' + IntToStr(Calls[0].Line - 1) + ',"character":' +
        IntToStr(Calls[0].Character - 1) + '}}}');
      B.EndObject;
      if AOp = lopCallers then
        Method := 'callHierarchy/incomingCalls'
      else
        Method := 'callHierarchy/outgoingCalls';
      Params := B.ToString;
    end;
  end;
  if not Sess.Transport.Request(Method, Params, ResJson, Err) then
    Exit;
  case AOp of
    lopSymbols, lopWorkspaceSymbols:
    begin
      if not LspParseSymbols(ResJson, Syms) then
      begin
        Err := 'lsp: bad symbols payload';
        Exit;
      end;
      Trunc := Length(Syms) >= kLspMaxItems;
      AText := FormatLspSymbols(Syms, Trunc);
    end;
    lopDefinition, lopReferences:
    begin
      if not LspParseLocations(ResJson, Locs) then
      begin
        Err := 'lsp: bad location payload';
        Exit;
      end;
      Trunc := Length(Locs) >= kLspMaxItems;
      if AOp = lopDefinition then
        Text := 'definitions'
      else
        Text := 'references';
      AText := FormatLspLocations(Text, Locs, Trunc);
    end;
    lopCallers, lopCallees:
    begin
      if not LspParseCalls(ResJson, AOp = lopCallers, Calls) then
      begin
        Err := 'lsp: bad call payload';
        Exit;
      end;
      Trunc := Length(Calls) >= kLspMaxItems;
      if AOp = lopCallers then
        Text := 'callers'
      else
        Text := 'callees';
      AText := FormatLspCalls(Text, Calls, Trunc);
    end;
  end;
  Result := True;
end;

function TLspManager.Diagnostics(const ARoot, APath: string;
  out ABlock: string; out Err: string): Boolean;
var
  Lang, Uri, ResJson: string;
  Spec: TLspServerSpec;
  Sess: TLspServerSession;
  Diags: TLspDiagnosticArray;
begin
  Result := False;
  ABlock := '';
  Err := '';
  Lang := LspLanguageForFile(APath);
  if Lang = '' then
  begin
    Err := 'lsp: unsupported file type';
    Exit;
  end;
  if not FindSpec(Lang, Spec) then
  begin
    Err := 'lsp: no server for language ' + Lang;
    Exit;
  end;
  if not EnsureServer(Spec, ARoot, Sess, Err) then
    Exit;
  Uri := LspUriFor(ARoot, APath);
  if not OpenDoc(Sess, Lang, ARoot, APath, Uri, Err) then
    Exit;
  if not Sess.Transport.Request('textDocument/diagnostic',
    '{"textDocument":{"uri":"' + Uri + '"}}', ResJson, Err) then
    Exit;
  if not LspParseDiagnostics(ResJson, Diags) then
  begin
    Err := 'lsp: bad diagnostics payload (server may not support pull)';
    Exit;
  end;
  ABlock := FormatDiagnosticsBlock(APath, Diags);
  Result := True;
end;

{ ── 默认管理器 ── }

function GetDefaultLspManager: TLspManager;
begin
  if GLspManager = nil then
    GLspManager := TLspManager.Create(DefaultLspServers);
  Result := GLspManager;
end;

procedure SetLspTransportFactory(AFactory: TLspTransportFactory);
begin
  GLspFactory := AFactory;
end;

procedure ResetDefaultLspManager;
begin
  if GLspManager <> nil then
  begin
    GLspManager.Shutdown;
    GLspManager.Free;
    GLspManager := nil;
  end;
end;

{ ── 工具入口 ── }

function LspStrField(const AInput: TJsonValue; const AName,
  ADefault: string): string;
begin
  if AInput.IsObject and AInput.ObjectHas(AName) then
    Result := AInput.ObjectGet(AName).AsStr.ToString
  else
    Result := ADefault;
end;

function LspIntField(const AInput: TJsonValue; const AName: string;
  ADefault: Integer): Integer;
begin
  if AInput.IsObject and AInput.ObjectHas(AName) then
    Result := Integer(AInput.ObjectGet(AName).AsInt)
  else
    Result := ADefault;
end;

function LspResolveScope(const ACtx: TToolContext; const AInput: TJsonValue;
  const ATool: string; out ARoot: string; out AResult: TToolResult): Boolean;
var
  Sub: string;
begin
  Result := False;
  ARoot := ACtx.LogicalRoot;
  if ARoot = '' then
  begin
    AResult := MakeErrResultCtx(ATool, '', AInput, 'empty logical root');
    Exit;
  end;
  Sub := LspStrField(AInput, 'path', '');
  if Sub = '' then
  begin
    AResult := MakeErrResultCtx(ATool, ARoot, AInput, 'path is required');
    Exit;
  end;
  if not IsPathSafe(ARoot, Sub) then
  begin
    AResult := MakeErrResultCtx(ATool, ARoot, AInput,
      'path outside logical root: ' + Sub);
    Exit;
  end;
  Result := True;
end;

function ToolLsp(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  Root, OpStr, Path, Query, Text, Err: string;
  Op: TLspOperation;
  Ln, Ch: Integer;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_LSP, ACtx.LogicalRoot, AInput,
      'input must be an object');
    Exit(False);
  end;
  OpStr := LspStrField(AInput, 'operation', '');
  if not LspOperationFromStr(OpStr, Op) then
  begin
    AResult := MakeErrResultCtx(TOOL_LSP, ACtx.LogicalRoot, AInput,
      'unknown operation (symbols|workspace_symbols|definition|references|callers|callees)');
    Exit(False);
  end;
  if not LspResolveScope(ACtx, AInput, TOOL_LSP, Root, AResult) then
    Exit(False);
  Path := LspStrField(AInput, 'path', '');
  Ln := LspIntField(AInput, 'line', 1);
  Ch := LspIntField(AInput, 'character', 1);
  Query := LspStrField(AInput, 'query', '');
  if (Op <> lopWorkspaceSymbols) and ((Ln < 1) or (Ch < 1)) then
  begin
    AResult := MakeErrResultCtx(TOOL_LSP, Root, AInput,
      'line/character must be >= 1');
    Exit(False);
  end;
  try
    if not GetDefaultLspManager.Query(Root, Op, Path, Ln, Ch, Query, Text,
      Err) then
    begin
      AResult := MakeToolResultError('', esInferring, TOOL_LSP + ': ' + Err);
      Exit(False);
    end;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_LSP, Root, AInput,
        'lsp failed: ' + E.Message);
      Exit(False);
    end;
  end;
  AResult := MakeToolResultOkText('', Text);
  Result := True;
end;

function ToolLspDiagnostics(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  Root, Path, Block, Err: string;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_LSPDIAGNOSTICS, ACtx.LogicalRoot,
      AInput, 'input must be an object');
    Exit(False);
  end;
  if not LspResolveScope(ACtx, AInput, TOOL_LSPDIAGNOSTICS, Root, AResult) then
    Exit(False);
  Path := LspStrField(AInput, 'path', '');
  try
    if not GetDefaultLspManager.Diagnostics(Root, Path, Block, Err) then
    begin
      AResult := MakeToolResultError('', esInferring, TOOL_LSPDIAGNOSTICS +
        ': ' + Err);
      Exit(False);
    end;
  except
    on E: Exception do
    begin
      AResult := MakeErrResultCtx(TOOL_LSPDIAGNOSTICS, Root, AInput,
        'lsp failed: ' + E.Message);
      Exit(False);
    end;
  end;
  AResult := MakeToolResultOkText('', Block);
  Result := True;
end;

end.
