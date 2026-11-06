unit code888.tui.lsp.bridge;

{**
 * T6.1 L4 — 编辑器 LSP 桥（layer 4：把 UI 编辑器端口接到 L3 client）。
 *
 * 只做「编辑器语义 ↔ LSP 协议语义」的转换，不碰进程/线程/管道：
 *   · 影子文档：每个打开文件持一个 owned `TTextBuffer`（AVL rope + 行首
 *     索引）；DidChange 在**改动前** buffer 上 `SnapEdit` 校验并计算
 *     UTF-16 跨行 range，再 `Edit` 推进。越界/码位中间 fail-closed（计数，
 *     不污染服务器版本）。
 *   · UTF-16 列：按行内字节累加 code units（4 字节码位 = 2），定位走
 *     buffer 行索引 O(log 行 + 行内字节)，绝不对整文件转码（1MiB 逐键退化）。
 *   · 能力：解析 initialize result 的 provider 键 → 11 项集合；未知键忽略。
 *   · 重放：同一连接重开前先 didClose 再 didOpen（LSP 不允许重复 open）；
 *     队列满丢增量时置 Sent=False + NeedClose，由 Flush 全量重同步。
 *   · 重启：client 的 `SessionGeneration` 单调 +1（首次 Start/重启成功），
 *     桥在任何入口发现代际变化即丢弃旧连接关闭墓碑并全量 didOpen；
 *     `code888/serverRestarted` 通知也在 UI 线程消费，不依赖轮询时序。
 *   · 响应/通知：包装 client 队列；错误响应转带 error/code/message 的
 *     JSON 交给页面（端口只有 payload 串）；serverRestarted/serverRequest
 *     不透传给页面。
 *
 * 线程契约：所有端口方法只在 UI 线程调用；client 队列本身线程安全。
 * 生命周期：client **借用**（bridge 不 Free/Stop），由装配点持有。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.text.buffer,
  code888.lsp.client,
  code888.tui.editor.lsp;

type
  { 字节 change 的应用结果；invalid 分支带原因便于门测/日志。 }
  TLspApplyResult = (larApplied, larInvalidRange, larInvalidUtf8,
    larStaleVersion);

{ 在 AText 上应用一次 UTF-8 字节 change；越界/非码位边界 fail-closed。 }
function LspApplyByteChange(const AText: string;
  const AChange: TEditorLspChange; out ANewText: string): TLspApplyResult;

{ 行内前缀（UTF-8）前 AByteCol 字节对应的 UTF-16 code unit 列号。
  AByteCol 越界钳到 [0, Length]；落在码位中间时按整码位计（clamp 向前）。 }
function LspUtf16ColOfByte(const ALinePrefix: string;
  AByteCol: Integer): Integer;

{ 全文字节偏移 → 0-based (line, UTF-16 character)。换行按 LSP 口径：
  \n 结束一行；\r\n 只在 \n 处换行（偏移落在 \r/\n 上都属上一行行尾）；
  孤立 \r 也结束一行；偏移落在码位中间时钳到该码位起点（caller 已验
  边界，这里只做 fail-soft 兜底）。行内按 UTF-8 逐码位累加 code units。 }
procedure LspPositionOfByte(const AText: string; AByteOffset: Integer;
  out ALine, ACharacter: Integer);

{ 全文任意字节区间 → LSP range JSON（支持跨行；character 为 UTF-16 列）。 }
function LspRangeJson(const AText: string;
  AStartByte, AEndByte: Integer): string;

{ 影子文档热路径：core TTextBuffer 定位 → 0-based (line, UTF-16 char)。
  O(log 行 + 行内字节)，不做全文扫描/转码；CRLF 的 \r 不计入 character。 }
procedure LspBufferPosition(const ABuf: TTextBuffer; AByteOffset: Int64;
  out ALine, ACharacter: Integer);
function LspRangeJsonForBuffer(const ABuf: TTextBuffer;
  AStartByte, AEndByte: Int64): string;

{ initialize result JSON（client 缓存的 result 对象）→ 11 项能力集。 }
function LspCapabilitiesFromInitialize(
  const AInitResultJson: string): TEditorLspCapabilities;

{ 路径 → file:// URI（Unix 绝对路径 / Windows 盘符；保留字符百分号转义）。 }
function LspPathToUri(const APath: string): string;

{ 创建编辑器端口。AClient 借用，调用方负责 Start/Stop/Free。 }
function LspEditorBridgeCreate(const AClient: TLspClientBase): IEditorLspPort;

implementation

const
  kHex: array[0..15] of Char = '0123456789ABCDEF';

function HexByte(AValue: Byte): string;
begin
  Result := kHex[AValue shr 4] + kHex[AValue and $0F];
end;

function IsUtf8Continuation(AValue: Byte): Boolean; inline;
begin
  Result := (AValue and $C0) = $80;
end;

function LspPathToUri(const APath: string): string;
var
  LI: Integer;
  LC: Char;
  LPath: string;
begin
  LPath := APath;
  { Windows 盘符：C:\x → /C:/x（LSP 服务器按 POSIX 风格 URI 解析）。 }
  if (System.Length(LPath) >= 2) and (LPath[2] = ':') then
  begin
    for LI := 1 to System.Length(LPath) do
      if LPath[LI] = '\' then
        LPath[LI] := '/';
    LPath := '/' + LPath;
  end;
  Result := 'file://';
  for LI := 1 to System.Length(LPath) do
  begin
    LC := LPath[LI];
    if (LC in ['A'..'Z', 'a'..'z', '0'..'9', '/', '-', '_', '.', '~', ':']) then
      Result := Result + LC
    else
      Result := Result + '%' + HexByte(Ord(LC));
  end;
end;

function LspApplyByteChange(const AText: string;
  const AChange: TEditorLspChange; out ANewText: string): TLspApplyResult;
var
  LLen, LEnd: Int64;
begin
  ANewText := AText;
  LLen := System.Length(AText);
  if (AChange.StartByte < 0) or (AChange.OldLen < 0) then
    Exit(larInvalidRange);
  LEnd := AChange.StartByte + AChange.OldLen;
  if LEnd > LLen then
    Exit(larInvalidRange);
  { UTF-8 边界：起点不能是续字节；终点后一字节也不能是续字节。 }
  if (AChange.StartByte > 0) and (AChange.StartByte < LLen) and
    IsUtf8Continuation(Ord(AText[AChange.StartByte + 1])) then
    Exit(larInvalidUtf8);
  if (LEnd > 0) and (LEnd < LLen) and
    IsUtf8Continuation(Ord(AText[LEnd + 1])) then
    Exit(larInvalidUtf8);
  ANewText := System.Copy(AText, 1, AChange.StartByte) + AChange.NewText +
    System.Copy(AText, LEnd + 1, System.Length(AText) - LEnd);
  Result := larApplied;
end;

function LspUtf16ColOfByte(const ALinePrefix: string;
  AByteCol: Integer): Integer;
var
  LI, LLen, LStep, LB: Integer;
begin
  LLen := System.Length(ALinePrefix);
  if AByteCol < 0 then
    AByteCol := 0;
  if AByteCol > LLen then
    AByteCol := LLen;
  Result := 0;
  LI := 1;
  while LI <= AByteCol do
  begin
    LB := Ord(ALinePrefix[LI]);
    if LB < $80 then
      LStep := 1
    else if (LB and $E0) = $C0 then
      LStep := 2
    else if (LB and $F0) = $E0 then
      LStep := 3
    else if (LB and $F8) = $F0 then
      LStep := 4
    else
      LStep := 1;
    { 4 字节码位（>U+FFFF）在 UTF-16 占 2 code units（surrogate pair）。 }
    if LStep = 4 then
      Inc(Result, 2)
    else
      Inc(Result);
    Inc(LI, LStep);
  end;
end;

procedure LspPositionOfByte(const AText: string; AByteOffset: Integer;
  out ALine, ACharacter: Integer);
var
  LI, LLen, LStep, LB: Integer;
begin
  LLen := System.Length(AText);
  if AByteOffset < 0 then
    AByteOffset := 0;
  if AByteOffset > LLen then
    AByteOffset := LLen;
  ALine := 0;
  ACharacter := 0;
  LI := 1; { 1-based 字节下标；循环处理严格位于偏移之前的字节 }
  while LI <= AByteOffset do
  begin
    LB := Ord(AText[LI]);
    if LB = 10 then { \n：换行 }
    begin
      Inc(ALine);
      ACharacter := 0;
      Inc(LI);
    end
    else if LB = 13 then { \r }
    begin
      if (LI < LLen) and (AText[LI + 1] = #10) then
        { CRLF：换行由随后的 \n 记账；偏移落在 \r 或 \n 上都停在本行尾。 }
        Inc(LI)
      else
      begin
        Inc(ALine);
        ACharacter := 0;
        Inc(LI);
      end;
    end
    else
    begin
      if LB < $80 then
        LStep := 1
      else if (LB and $E0) = $C0 then
        LStep := 2
      else if (LB and $F0) = $E0 then
        LStep := 3
      else if (LB and $F8) = $F0 then
        LStep := 4
      else
        LStep := 1;
      { 偏移落在码位中间：钳到该码位起点（不吞半个字符）。 }
      if LI + LStep - 1 > AByteOffset then
        Break;
      if LStep = 4 then
        Inc(ACharacter, 2)
      else
        Inc(ACharacter);
      Inc(LI, LStep);
    end;
  end;
end;

function LspRangeJson(const AText: string;
  AStartByte, AEndByte: Integer): string;
var
  LStartLine, LStartChar, LEndLine, LEndChar: Integer;
begin
  LspPositionOfByte(AText, AStartByte, LStartLine, LStartChar);
  LspPositionOfByte(AText, AEndByte, LEndLine, LEndChar);
  Result := '{"start":{"line":' + IntToStr(LStartLine) +
    ',"character":' + IntToStr(LStartChar) + '},"end":{"line":' +
    IntToStr(LEndLine) + ',"character":' + IntToStr(LEndChar) + '}}';
end;

procedure LspBufferPosition(const ABuf: TTextBuffer; AByteOffset: Int64;
  out ALine, ACharacter: Integer);
var
  LRow, LCol, LLen: Integer;
  LLine: string;
begin
  ALine := 0;
  ACharacter := 0;
  if (ABuf = nil) or (not ABuf.ByteToRowCol(AByteOffset, LRow, LCol)) then
    Exit;
  ALine := LRow;
  LLine := ABuf.LineText(LRow);
  LLen := System.Length(LLine);
  if LCol < 0 then
    LCol := 0;
  if LCol > LLen then
    LCol := LLen;
  { CRLF：buffer 把 \r 当行内字节，LSP character 只算行内容，不含 \r。
    偏移停在 \r/\n 上都映射到同一行尾列（与 LspPositionOfByte 同口径）。 }
  if (LLen > 0) and (LLine[LLen] = #13) and (LCol >= LLen) then
    Dec(LCol);
  ACharacter := LspUtf16ColOfByte(LLine, LCol);
end;

function LspRangeJsonForBuffer(const ABuf: TTextBuffer;
  AStartByte, AEndByte: Int64): string;
var
  LStartLine, LStartChar, LEndLine, LEndChar: Integer;
begin
  LspBufferPosition(ABuf, AStartByte, LStartLine, LStartChar);
  LspBufferPosition(ABuf, AEndByte, LEndLine, LEndChar);
  Result := '{"start":{"line":' + IntToStr(LStartLine) +
    ',"character":' + IntToStr(LStartChar) + '},"end":{"line":' +
    IntToStr(LEndLine) + ',"character":' + IntToStr(LEndChar) + '}}';
end;

function ProviderOn(const AValue: TJsonValue): Boolean;
begin
  if AValue.IsBool then
    Result := AValue.AsBool
  else
    Result := True; { object/array = 声明开启 }
end;

function LspCapabilitiesFromInitialize(
  const AInitResultJson: string): TEditorLspCapabilities;
var
  LDoc: IJsonDocument;
  LRoot, LCaps: TJsonValue;

  procedure Mark(const AKey: string; ACap: TEditorLspCapability);
  begin
    if LCaps.ObjectHas(AKey) and ProviderOn(LCaps.ObjectGet(AKey)) then
      Include(Result, ACap);
  end;

begin
  Result := [];
  if AInitResultJson = '' then
    Exit;
  LDoc := JsonParse(AInitResultJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if LRoot.ObjectHas('capabilities') and
    LRoot.ObjectGet('capabilities').IsObject then
    LCaps := LRoot.ObjectGet('capabilities')
  else
    LCaps := LRoot;
  Mark('completionProvider', elcCompletion);
  Mark('hoverProvider', elcHover);
  Mark('signatureHelpProvider', elcSignature);
  Mark('definitionProvider', elcDefinition);
  Mark('referencesProvider', elcReferences);
  Mark('renameProvider', elcRename);
  Mark('codeActionProvider', elcCodeAction);
  Mark('documentFormattingProvider', elcFormat);
  Mark('semanticTokensProvider', elcSemanticTokens);
  Mark('inlayHintProvider', elcInlayHints);
  Mark('diagnosticProvider', elcDiagnostics);
end;

type
  TEditorLspDoc = record
    Path: string;
    Buf: TTextBuffer;    { owned；AVL rope + 行首索引，热路径 O(log n + 行内) }
    LangId: string;
    Uri: string;
    Version: Int64;
    Sent: Boolean;       { 服务器已知该文档（didOpen 已入队） }
    NeedClose: Boolean;  { 服务器可能仍有旧文档：重开前必须先 didClose }
    Closed: Boolean;     { 编辑器已关，只等 didClose 入队成功后移除 }
  end;

  TEditorLspBridge = class(TInterfacedObject, IEditorLspPort)
  private
    FClient: TLspClientBase;
    FDocs: array of TEditorLspDoc;
    FCaps: TEditorLspCapabilities;
    FReady: Boolean;
    FBadChanges: Int64;
    FResyncs: Int64;
    FSavesDropped: Int64;
    FGeneration: Int64;
    function DocIndex(const APath: string): Integer;
    function AddDoc(const APath: string): Integer;
    procedure RemoveDoc(AIndex: Integer);
    procedure ResetForNewSession;
    procedure RefreshReady;
    procedure FlushUnsentDocs;
    function SendDidOpen(AIndex: Integer): Boolean;
    function SendDidClose(AIndex: Integer): Boolean;
    function ParamsDidOpen(const ADoc: TEditorLspDoc): string;
    function ParamsDidChange(const ADoc: TEditorLspDoc; AVersion: Int64;
      const ARangeJson, AText: string): string;
    function ParamsDidSave(const ADoc: TEditorLspDoc): string;
    function ParamsDidClose(const ADoc: TEditorLspDoc): string;
    function ErrorPayload(ACode: Integer; const AMessage: string): string;
  public
    constructor Create(const AClient: TLspClientBase);
    destructor Destroy; override;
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
    property BadChanges: Int64 read FBadChanges;
    property Resyncs: Int64 read FResyncs;
    property SavesDropped: Int64 read FSavesDropped;
  end;

constructor TEditorLspBridge.Create(const AClient: TLspClientBase);
begin
  inherited Create;
  FClient := AClient;
  FDocs := nil;
  FCaps := [];
  FReady := False;
  FBadChanges := 0;
  FResyncs := 0;
  FSavesDropped := 0;
  FGeneration := 0;
end;

destructor TEditorLspBridge.Destroy;
var
  LI: Integer;
begin
  for LI := 0 to System.High(FDocs) do
    FDocs[LI].Buf.Free;
  FDocs := nil;
  inherited Destroy;
end;

function TEditorLspBridge.DocIndex(const APath: string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to High(FDocs) do
    if FDocs[LI].Path = APath then
      Exit(LI);
  Result := -1;
end;

function TEditorLspBridge.AddDoc(const APath: string): Integer;
begin
  Result := DocIndex(APath);
  if Result >= 0 then
    Exit;
  SetLength(FDocs, System.Length(FDocs) + 1);
  Result := High(FDocs);
  FDocs[Result].Path := APath;
  FDocs[Result].Buf := nil;
  FDocs[Result].LangId := '';
  FDocs[Result].Uri := LspPathToUri(APath);
  FDocs[Result].Version := 0;
  FDocs[Result].Sent := False;
  FDocs[Result].NeedClose := False;
  FDocs[Result].Closed := False;
end;

procedure TEditorLspBridge.RemoveDoc(AIndex: Integer);
var
  LJ: Integer;
begin
  FDocs[AIndex].Buf.Free;
  FDocs[AIndex].Buf := nil;
  for LJ := AIndex to System.High(FDocs) - 1 do
    FDocs[LJ] := FDocs[LJ + 1];
  SetLength(FDocs, System.Length(FDocs) - 1);
end;

procedure TEditorLspBridge.ResetForNewSession;
var
  LI: Integer;
begin
  FGeneration := FClient.SessionGeneration;
  FReady := False;
  FCaps := [];
  { 新连接没有任何文档：上一连接的关闭墓碑直接丢弃；其余清 NeedClose
    （新服务器不需要先 close），等 RefreshReady 全量 didOpen 重放。 }
  LI := System.High(FDocs);
  while LI >= 0 do
  begin
    if FDocs[LI].Closed then
      RemoveDoc(LI)
    else
    begin
      FDocs[LI].Sent := False;
      FDocs[LI].NeedClose := False;
    end;
    Dec(LI);
  end;
end;

procedure TEditorLspBridge.RefreshReady;
begin
  { 任何入口发现会话代际变化（首次 Start/重启）都先换基线，避免把上一
    连接的关闭墓碑发到新服务器。 }
  if FClient.SessionGeneration <> FGeneration then
    ResetForNewSession;
  if not (FClient.State = lcsReady) then
  begin
    FReady := False;
    Exit;
  end;
  if not FReady then
  begin
    FCaps := LspCapabilitiesFromInitialize(FClient.InitResultJson);
    FReady := True;
    { 首次就绪/重启后就绪：把影子文档全部重放。 }
    FlushUnsentDocs;
  end
  else
    FlushUnsentDocs;
end;

procedure TEditorLspBridge.FlushUnsentDocs;
var
  LI: Integer;
begin
  if not FReady then
    Exit;
  { 先补发「编辑器已关但队列曾满」的 didClose（成功即移除），再补发
    didOpen；倒序遍历使 RemoveDoc 不跳项。 }
  for LI := System.High(FDocs) downto 0 do
    if FDocs[LI].Closed then
    begin
      { 新连接/从未 didOpen：服务器没有该文档，直接移除墓碑；只有旧连接
        仍可能开着（Sent/NeedClose）时才补发 didClose。 }
      if ((not FDocs[LI].Sent) and (not FDocs[LI].NeedClose)) or
        SendDidClose(LI) then
        RemoveDoc(LI);
    end
    else if not FDocs[LI].Sent then
      SendDidOpen(LI);
end;

function TEditorLspBridge.ParamsDidOpen(const ADoc: TEditorLspDoc): string;
var
  LB: IJsonBuilder;
begin
  LB := JsonBuilder(256);
  LB.BeginObject;
  LB.Key('textDocument');
  LB.BeginObject;
  LB.Key('uri'); LB.Str(ADoc.Uri);
  LB.Key('languageId'); LB.Str(ADoc.LangId);
  LB.Key('version'); LB.Int(ADoc.Version);
  LB.Key('text');
  if ADoc.Buf <> nil then
    LB.Str(ADoc.Buf.Content)
  else
    LB.Str('');
  LB.EndObject;
  LB.EndObject;
  Result := LB.ToString;
end;

function TEditorLspBridge.SendDidClose(AIndex: Integer): Boolean;
begin
  Result := FClient.NotifyExact('textDocument/didClose',
    ParamsDidClose(FDocs[AIndex]));
  if Result then
  begin
    FDocs[AIndex].Sent := False;
    FDocs[AIndex].NeedClose := False;
  end;
end;

function TEditorLspBridge.SendDidOpen(AIndex: Integer): Boolean;
begin
  { 同一连接重放前先关旧文档：LSP 不允许对已打开文档重复 didOpen。
    关闭入队失败则保留 NeedClose，下一拍 RefreshReady 重试。 }
  if FDocs[AIndex].NeedClose then
  begin
    if not SendDidClose(AIndex) then
      Exit(False);
    FDocs[AIndex].NeedClose := False;
  end;
  Result := FClient.NotifyExact('textDocument/didOpen',
    ParamsDidOpen(FDocs[AIndex]));
  if Result then
    FDocs[AIndex].Sent := True;
end;

function TEditorLspBridge.ParamsDidChange(const ADoc: TEditorLspDoc;
  AVersion: Int64; const ARangeJson, AText: string): string;
var
  LB: IJsonBuilder;
begin
  LB := JsonBuilder(256);
  LB.BeginObject;
  LB.Key('textDocument');
  LB.BeginObject;
  LB.Key('uri'); LB.Str(ADoc.Uri);
  LB.Key('version'); LB.Int(AVersion);
  LB.EndObject;
  LB.Key('contentChanges');
  LB.BeginArray;
  LB.BeginObject;
  LB.Key('range'); LB.RawJson(ARangeJson);
  LB.Key('text'); LB.Str(AText);
  LB.EndObject;
  LB.EndArray;
  LB.EndObject;
  Result := LB.ToString;
end;

function TEditorLspBridge.ParamsDidSave(const ADoc: TEditorLspDoc): string;
var
  LB: IJsonBuilder;
begin
  LB := JsonBuilder(128);
  LB.BeginObject;
  LB.Key('textDocument');
  LB.BeginObject;
  LB.Key('uri'); LB.Str(ADoc.Uri);
  LB.EndObject;
  LB.EndObject;
  Result := LB.ToString;
end;

function TEditorLspBridge.ParamsDidClose(const ADoc: TEditorLspDoc): string;
begin
  Result := ParamsDidSave(ADoc);
end;

function TEditorLspBridge.ErrorPayload(ACode: Integer;
  const AMessage: string): string;
var
  LB: IJsonBuilder;
begin
  LB := JsonBuilder(128);
  LB.BeginObject;
  LB.Key('error');
  LB.BeginObject;
  LB.Key('code'); LB.Int(ACode);
  LB.Key('message'); LB.Str(AMessage);
  LB.EndObject;
  LB.EndObject;
  Result := LB.ToString;
end;

procedure TEditorLspBridge.DidOpen(const APath, AText, ALangId: string);
var
  LI: Integer;
  LWasKnown: Boolean;
  LNewBuf: TTextBuffer;
begin
  LI := DocIndex(APath);
  if LI >= 0 then
  begin
    { 幂等：同一路径同内容/语言重复 DidOpen（编辑器换页常见）不重发，
      避免对已打开文档重复 didOpen（LSP 协议违规）。Content 仅在换页时
      取一次，不是逐键路径。 }
    if (not FDocs[LI].Closed) and (FDocs[LI].Buf <> nil) and
      (FDocs[LI].Buf.Content = AText) and (FDocs[LI].LangId = ALangId) then
    begin
      RefreshReady;
      Exit;
    end;
    { 内容变化或此前的关闭尚未确认：服务器可能仍有旧文档，先关后开。 }
    LWasKnown := FDocs[LI].Sent or FDocs[LI].NeedClose;
    LNewBuf := TTextBuffer.Create(AText);
    FDocs[LI].Buf.Free;
    FDocs[LI].Buf := LNewBuf;
    FDocs[LI].Closed := False;
    FDocs[LI].LangId := ALangId;
    FDocs[LI].Version := 0;
    FDocs[LI].Sent := False;
    FDocs[LI].NeedClose := LWasKnown;
  end
  else
  begin
    LI := AddDoc(APath);
    FDocs[LI].Buf := TTextBuffer.Create(AText);
    FDocs[LI].LangId := ALangId;
    FDocs[LI].Version := 0;
    FDocs[LI].Sent := False;
    FDocs[LI].NeedClose := False;
    FDocs[LI].Closed := False;
  end;
  RefreshReady;
  { RefreshReady 的 FlushUnsentDocs 可能已发过本文件；只在仍未发时补发。 }
  if FReady and (not FDocs[LI].Sent) then
    SendDidOpen(LI);
end;

procedure TEditorLspBridge.DidChange(const APath: string; AVersion: Int64;
  const AChange: TEditorLspChange);
var
  LI: Integer;
  LRange, LParams: string;
  LSnapStart, LSnapRemove: Int64;
  LWasOpen: Boolean;
begin
  LI := DocIndex(APath);
  if LI < 0 then
  begin
    Inc(FBadChanges);
    Exit;
  end;
  if FDocs[LI].Closed or (FDocs[LI].Buf = nil) then
  begin
    Inc(FBadChanges);
    Exit; { 已关文档仍收到变更：编辑器/装配错误，fail-closed }
  end;
  if AVersion <= FDocs[LI].Version then
  begin
    Inc(FBadChanges);
    Exit; { 乱序/重放：丢弃，不污染服务器版本 }
  end;
  { SnapEdit 把越界/码位中间的 range 归一化；归一化后与请求不一致说明
    编辑器给的边界非法，fail-closed（不猜、不截半字符）。 }
  FDocs[LI].Buf.SnapEdit(AChange.StartByte, AChange.OldLen, LSnapStart,
    LSnapRemove);
  if (LSnapStart <> AChange.StartByte) or (LSnapRemove <> AChange.OldLen) then
  begin
    Inc(FBadChanges);
    Exit;
  end;
  { range 基于**改动前** buffer；O(log 行 + 行内字节)。 }
  LRange := LspRangeJsonForBuffer(FDocs[LI].Buf, LSnapStart,
    LSnapStart + LSnapRemove);
  LWasOpen := FDocs[LI].Sent and (not FDocs[LI].NeedClose);
  { 先推进影子：后续任何重开都用最新全文。 }
  FDocs[LI].Buf.Edit(LSnapStart, LSnapRemove, AChange.NewText);
  FDocs[LI].Version := AVersion;
  FDocs[LI].Closed := False;
  RefreshReady;
  if (not FReady) or (not LWasOpen) or FDocs[LI].NeedClose then
  begin
    { 未就绪/服务器不知道文档/正在等待 close+open：didOpen 全量已含本次
      改动，不再补发增量。 }
    Exit;
  end;
  LParams := ParamsDidChange(FDocs[LI], AVersion, LRange, AChange.NewText);
  if not FClient.NotifyExact('textDocument/didChange', LParams) then
  begin
    { 入队满：不能静默丢增量（服务器会与影子分叉）。清 Sent 让 Flush
      真正看到该文档，NeedClose 保证同一连接先 close 再全量 didOpen。 }
    FDocs[LI].Sent := False;
    FDocs[LI].NeedClose := True;
    Inc(FResyncs);
    RefreshReady;
  end;
end;

procedure TEditorLspBridge.DidSave(const APath: string);
var
  LI: Integer;
begin
  LI := DocIndex(APath);
  if LI < 0 then
    Exit;
  RefreshReady;
  if FReady and FDocs[LI].Sent then
    if not FClient.NotifyExact('textDocument/didSave',
      ParamsDidSave(FDocs[LI])) then
      { didSave 丢只影响保存动作（如 format-on-save），文档状态仍一致；
        不能标记未同步/重开，否则会对已打开文档重复 didOpen。 }
      Inc(FSavesDropped);
end;

procedure TEditorLspBridge.DidClose(const APath: string);
var
  LI: Integer;
begin
  LI := DocIndex(APath);
  if LI < 0 then
    Exit;
  RefreshReady;
  if FDocs[LI].Sent or FDocs[LI].NeedClose then
  begin
    if SendDidClose(LI) then
      RemoveDoc(LI)
    else
    begin
      { 关闭入队失败：保留墓碑，RefreshReady 补发成功后移除；期间拒绝
        该路径的变更（Closed=True）。NeedClose 保持 True 表示服务器可能
        仍有旧文档，未来同路径 DidOpen 必须先关后开。 }
      FDocs[LI].Closed := True;
      FDocs[LI].Sent := False;
      FDocs[LI].NeedClose := True;
      FDocs[LI].Buf.Free; { 墓碑只需 URI；关文档不占 1MiB 影子 }
      FDocs[LI].Buf := nil;
    end;
  end
  else
    RemoveDoc(LI); { 服务器从未见过该文档：无需 didClose }
end;

function TEditorLspBridge.Request(const AMethod,
  AParamsJson: string): Int64;
begin
  RefreshReady;
  if not FReady then
    Exit(0);
  Result := FClient.Request(AMethod, AParamsJson);
end;

procedure TEditorLspBridge.Cancel(ARequestId: Int64);
begin
  FClient.Cancel(ARequestId);
end;

function TEditorLspBridge.TryTakeResponse(out ARequestId: Int64;
  out APayloadJson: string): Boolean;
var
  LResp: TLspClientResponse;
begin
  ARequestId := 0;
  APayloadJson := '';
  { 只轮询响应的消费方也要能把 deferred didOpen/重放推出去。 }
  RefreshReady;
  if not FClient.TryTakeResponse(LResp) then
    Exit(False);
  ARequestId := LResp.Id;
  if LResp.ErrorCode = 0 then
    APayloadJson := LResp.ResultJson
  else
    APayloadJson := ErrorPayload(LResp.ErrorCode, LResp.ErrorMessage);
  Result := True;
end;

function TEditorLspBridge.TryTakeNotification(out AMethod,
  APayloadJson: string): Boolean;
var
  LMethod, LParams: string;
begin
  AMethod := '';
  APayloadJson := '';
  { 关键顺序：先排空 client 通知，最后才 RefreshReady/补发。若先刷新，
    重启通知还在队列时会把旧连接的 didClose/didOpen 补发到新服务器。 }
  repeat
    if not FClient.TryTakeNotification(LMethod, LParams) then
    begin
      RefreshReady;
      Exit(False);
    end;
    if LMethod = 'code888/serverRestarted' then
    begin
      { 新连接：丢弃墓碑/清 NeedClose/能力重解析，再全量重放 didOpen。 }
      ResetForNewSession;
      RefreshReady;
      Continue;
    end;
    if LMethod = 'code888/serverRequest' then
      Continue; { 服务器请求已由 client 回空结果，页面暂不消费 }
    { 普通通知返回前先确保影子文档已同步（不阻塞，纯入队）。 }
    RefreshReady;
    AMethod := LMethod;
    APayloadJson := LParams;
    Exit(True);
  until False;
end;

function TEditorLspBridge.Capabilities: TEditorLspCapabilities;
begin
  RefreshReady;
  if FReady then
    Result := FCaps
  else
    Result := [];
end;

function LspEditorBridgeCreate(const AClient: TLspClientBase): IEditorLspPort;
begin
  Result := TEditorLspBridge.Create(AClient);
end;

end.
