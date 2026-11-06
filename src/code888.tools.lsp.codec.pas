unit code888.tools.lsp.codec;

{**
 * tools/lsp.codec — LSP 纯编解码叶（Wave 3 刀 11 拆分）。
 * 单职责：Content-Length 成帧 + JSON-RPC 组包/解包 + symbols/locations/
 * calls/diagnostics 纯解析 + 文本格式化；无 IO、无进程、无状态。
 * 目标拆分：原 code888.tools.lsp 内纯块下沉至此（tools-impl 叶）；
 * lsp 仅类型别名 + inline 薄转发，调用方经原单元零改动。
 * 纯依赖：nextpas.core.*；永不 uses tools.lsp（防循环）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value;

const
  kLspMaxItems = 50; { 单次结果上限（截断 marker；lsp 单源） }
  { 帧头/帧体上限：头 64KiB、体 64MiB（transport 读侧另有 16MiB 缓冲帽）。 }
  kLspMaxHeaderBytes = 64 * 1024;
  kLspMaxFrameBytes = 64 * 1024 * 1024;
  kLspPrefix = 'lsp: ';
  { R820 JSON-RPC 版本文面单源（LspBuildRequest + LspBuildNotify 两腿手写
    '2.0'，改词须两改；此处叶常量唯一文本环，两腿同词消费，门测同词钉住）。 }
  kLspJsonRpcVersion = '2.0';
function LspText(const AWhat: string): string;
function LspDetailText(const AWhat, ADetail: string): string;

type
  TLspOperation = (lopSymbols, lopWorkspaceSymbols, lopDefinition,
    lopReferences, lopCallers, lopCallees);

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

{ 纯逻辑（直测；无 IO/进程） }
function LspLanguageForFile(const AFileName: string): string;
function LspOperationFromStr(const S: string; out AOp: TLspOperation): Boolean;
function LspOperationToStr(AOp: TLspOperation): string;
function LspFrameEncode(const ABody: string): string;
{ 帧头解码三态：need-more 保留半帧继续等；frame 成功；bad-header 必须
  fail-fast（畸形/重复/超长 Content-Length），否则 worker 会永久等待。 }
type
  TLspFrameDecodeResult = (lfdNeedMore, lfdFrame, lfdBadHeader);

function LspFrameDecodeEx(var ABuffer: string;
  out ABody: string): TLspFrameDecodeResult;
function LspFrameDecode(var ABuffer: string; out ABody: string): Boolean;
function LspBuildRequest(AId: Integer; const AMethod,
  AParamsJson: string): string;
function LspBuildNotify(const AMethod, AParamsJson: string): string;
function ViewStr(const V: TJsonValue): string;
{ 统一信封分派（T6.1）：response / server-request / notification / invalid。
  现有 LspParseResponse 只能按已知 id 取 result，无法处理
  `workspace/configuration` 等**服务器发起的请求**；本函数只做分类与字段
  抽取（result/error 为 JSON 串），不做业务解释。解析失败返回 False。 }
type
  TLspEnvelopeKind = (lekResponse, lekRequest, lekNotification, lekInvalid);

function LspParseEnvelope(const ABody: string; out AKind: TLspEnvelopeKind;
  out AId: Int64; out AMethod, AParamsJson, AResultJson,
  AErrorJson: string): Boolean;
{ 同 LspParseEnvelope，但额外输出原始 id JSON（number 或 string 原样）。
  服务器发起的请求允许 string id；回包必须原样回显，不能强转 Int64。 }
function LspParseEnvelopeEx(const ABody: string; out AKind: TLspEnvelopeKind;
  out AId: Int64; out AIdJson: string; out AMethod, AParamsJson,
  AResultJson, AErrorJson: string): Boolean;
function LspParseResponse(const AFrameBody: string; AId: Integer;
  out AResultJson: string; out Err: string): Boolean;
function UriToRel(const AUri: string): string;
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

implementation

uses
  nextpas.core.json.builder,
  nextpas.core.path,
  nextpas.core.text.conv;

function LspText(const AWhat: string): string;
begin
  Result := kLspPrefix + AWhat;
end;
function LspDetailText(const AWhat, ADetail: string): string;
begin
  Result := kLspPrefix + AWhat + ': ' + ADetail;
end;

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

function LspFrameDecodeEx(var ABuffer: string;
  out ABody: string): TLspFrameDecodeResult;
var
  HdrEnd, I, N: Integer;
  Code: Int64;
  Num: string;
  LSeenLength: Boolean;
begin
  ABody := '';
  HdrEnd := Pos(#13#10#13#10, ABuffer);
  if HdrEnd = 0 then
  begin
    { 头未收全：超过头帽即坏头，避免只发头不发的服务器撑爆缓冲。 }
    if Length(ABuffer) > kLspMaxHeaderBytes then
      Exit(lfdBadHeader);
    Exit(lfdNeedMore);
  end;
  if HdrEnd > kLspMaxHeaderBytes then
    Exit(lfdBadHeader);

  N := 0;
  LSeenLength := False;
  I := 1;
  while I < HdrEnd do
  begin
    if (I + 14 < HdrEnd) and
      (LowerCase(Copy(ABuffer, I, 15)) = 'content-length:') then
    begin
      if LSeenLength then
        Exit(lfdBadHeader); { 重复 Content-Length：拒绝，不猜哪个生效 }
      LSeenLength := True;
      Num := '';
      I := I + 15;
      while (I < HdrEnd) and (ABuffer[I] in [' ', #9]) do
        Inc(I);
      while (I < HdrEnd) and (ABuffer[I] in ['0'..'9']) do
      begin
        Num := Num + ABuffer[I];
        Inc(I);
      end;
      if not TryStrToInt64(Num, Code) then
        Exit(lfdBadHeader);
      { 数字后只允许空白再 CR/LF；"12x" 这类垃圾值必须拒绝。 }
      while (I < HdrEnd) and (ABuffer[I] in [' ', #9]) do
        Inc(I);
      if (I <= HdrEnd) and (ABuffer[I] <> #13) and (ABuffer[I] <> #10) then
        Exit(lfdBadHeader);
      if (Code < 0) or (Code > kLspMaxFrameBytes) then
        Exit(lfdBadHeader);
      N := Integer(Code);
      { 不 Break：继续扫完头部，重复 Content-Length 必须判坏头。 }
    end;
    while (I < HdrEnd) and (ABuffer[I] <> #10) do
      Inc(I);
    Inc(I);
  end;
  if N <= 0 then
    Exit(lfdBadHeader); { 有头终止符却没有可用 Content-Length }

  if Length(ABuffer) < HdrEnd + 3 + N then
    Exit(lfdNeedMore);
  ABody := Copy(ABuffer, HdrEnd + 4, N);
  Delete(ABuffer, 1, HdrEnd + 3 + N);
  Result := lfdFrame;
end;

function LspFrameDecode(var ABuffer: string; out ABody: string): Boolean;
begin
  Result := LspFrameDecodeEx(ABuffer, ABody) = lfdFrame;
end;

function LspBuildRequest(AId: Integer; const AMethod,
  AParamsJson: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('jsonrpc'); B.Str(kLspJsonRpcVersion);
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
  B.Key('jsonrpc'); B.Str(kLspJsonRpcVersion);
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

function LspParseEnvelopeEx(const ABody: string; out AKind: TLspEnvelopeKind;
  out AId: Int64; out AIdJson: string; out AMethod, AParamsJson,
  AResultJson, AErrorJson: string): Boolean;
var
  Doc: IJsonDocument;
  R: TJsonValue;
begin
  Result := False;
  AKind := lekInvalid;
  AId := 0;
  AIdJson := '';
  AMethod := '';
  AParamsJson := '';
  AResultJson := '';
  AErrorJson := '';
  Doc := JsonParse(ABody);
  if Doc.HasError then
    Exit;
  R := Doc.Root;
  if not R.IsObject then
    Exit;
  if R.ObjectHas('method') then
    AMethod := ViewStr(R.ObjectGet('method'));
  if R.ObjectHas('params') then
    AParamsJson := JsonStringify(R.ObjectGet('params'));
  if R.ObjectHas('result') then
    AResultJson := JsonStringify(R.ObjectGet('result'));
  if R.ObjectHas('error') then
    AErrorJson := JsonStringify(R.ObjectGet('error'));
  if R.ObjectHas('id') then
  begin
    { 原始 id 保真：number 保持数字、string 保持字符串（含转义）。 }
    AIdJson := JsonStringify(R.ObjectGet('id'));
    AId := R.ObjectGet('id').AsInt;
    if AMethod <> '' then
      AKind := lekRequest
    else if R.ObjectHas('result') or R.ObjectHas('error') then
      AKind := lekResponse
    else
      AKind := lekInvalid;
  end
  else if AMethod <> '' then
    AKind := lekNotification
  else
    AKind := lekInvalid;
  Result := True;
end;

function LspParseEnvelope(const ABody: string; out AKind: TLspEnvelopeKind;
  out AId: Int64; out AMethod, AParamsJson, AResultJson,
  AErrorJson: string): Boolean;
var
  LIdJson: string;
begin
  Result := LspParseEnvelopeEx(ABody, AKind, AId, LIdJson, AMethod,
    AParamsJson, AResultJson, AErrorJson);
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
    Err := LspText('bad response json');
    Exit;
  end;
  R := Doc.Root;
  if not R.IsObject then
  begin
    Err := LspText('response not object');
    Exit;
  end;
  if R.ObjectHas('id') and (R.ObjectGet('id').AsInt <> AId) then
  begin
    Err := LspText('id mismatch');
    Exit;
  end;
  if R.ObjectHas('error') then
  begin
    E := R.ObjectGet('error');
    if E.IsObject and E.ObjectHas('message') then
      Err := LspText(ViewStr(E.ObjectGet('message')))
    else
      Err := LspText('unknown error');
    Exit;
  end;
  if not R.ObjectHas('result') then
  begin
    Err := LspText('no result');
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

end.
