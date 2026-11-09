unit code888.tui.editor.diagnostics;

{**
 * editor.diagnostics — 编辑器诊断纯模型（T6.2 L1，依赖拓扑 L0 纯叶，零 IO/线程）。
 *
 * 只做「LSP publishDiagnostics params → 编辑器可消费记录」：
 *   · 解析 `textDocument/publishDiagnostics` 的 params（uri + diagnostics 数组）；
 *   · 每条保留 LSP 原始 line/character（0-based、UTF-16 code units）与
 *     由 TTextBuffer 换算出的 UTF-8 字节 StartByte/EndByte（跨行 range）；
 *   · severity 1..4 → edsError/Warning/Information/Hint；message/source/code；
 *   · per-URI **整组替换**（LSP 语义：publish 是该文档当前全量诊断），空数组
 *     即清除；per-file 帽 + 累计 Dropped，防诊断洪泛无限增长。
 *
 * 不渲染、不轮询端口：L2 消费面（gutter sign / 行内下划线 / 问题面板）
 * 只经 `LineSign` + `LineSpansInto` 读取，渲染细节留在 session.editor /
 * rowrender；本单元零 code888 依赖，可被 session.editor / 面板 / 门测复用。
 *
 * 位置换算：
 *   · line 超出 buffer 行数 → 钳到 ByteEnd（文末）；
 *   · character 超出该行 UTF-16 长度 → 钳到行尾（EOL 之前）；
 *   · character 落在 surrogate pair 中间 → 按整码位向前钳（LSP 不应发这种
 *     position；fail-soft 不落半字符）。
 *   · CRLF/LF 由 TTextBuffer.LineText 已去 EOL，行起点用 LineStart 单源。
 *
 * 复用（全局规则 §8）：
 *   · JSON/行索引/整数格式化全部走 core（json.value/text.buffer/text.conv），
 *     不造第二套解析器或行表；数组顺序遍历复用 core 官方
 *     ArrayFirst/ArrayNext 游标（ArrayGet(I) 每步从表头走是 O(n^2)）。
 *   · 与 `code888.tools.lsp.codec.LspParseDiagnostics` 的分工：codec 是 agent
 *     tools 的**展示摘要**（1-based、只取 start、按 50 截断），本单元是编辑器
 *     **精确模型**（0-based start/end、字节偏移、source/code、per-file 全量），
 *     不复用其截断/1-based 语义，也不改 codec 行为。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.buffer,
  nextpas.core.text.conv;

const
  { 单文件诊断上限：1000 条渲染目标留 4× 余量；超帽累计 Dropped。 }
  kEditorDiagnosticMaxPerFile = 4096;

type
  TEditorDiagnosticSeverity = (edsError, edsWarning, edsInformation, edsHint);

  { 一条诊断。Line/Character 为 LSP 0-based UTF-16 code units；StartByte/
    EndByte 为当前影子文档的 UTF-8 字节偏移（ABuf=nil 时为 0）。 }
  TEditorDiagnostic = record
    Uri: string;
    StartLine: Integer;
    StartCharacter: Integer;
    EndLine: Integer;
    EndCharacter: Integer;
    StartByte: Int64;
    EndByte: Int64;
    Severity: TEditorDiagnosticSeverity;
    Message: string;
    Source: string;
    Code: string;
  end;
  TEditorDiagnosticArray = array of TEditorDiagnostic;

{ LSP severity（1=error..4=hint；缺失/未知 → information，与既有 tools
  摘要的默认 3 一致）。 }
function EditorDiagnosticSeverityOfLsp(AValue: Int64): TEditorDiagnosticSeverity;
function EditorDiagnosticSeverityName(ASeverity: TEditorDiagnosticSeverity): string;
{ 排序用：error=0, warning=1, information=2, hint=3。 }
function EditorDiagnosticSeverityRank(ASeverity: TEditorDiagnosticSeverity): Integer;
{ gutter 符号列单字符：E / W / I / H（T6.2 L2）。 }
function EditorDiagnosticSeveritySign(ASeverity: TEditorDiagnosticSeverity): AnsiChar;

{ 行内前缀（UTF-16 code units）→ UTF-8 字节偏移；ALineStartByte 由调用方
  行表给（TTextBuffer.LineStart / IInputEditor.LineStart 同一语义）。 }
function EditorDiagnosticByteOfLineText(const ALineText: string;
  ALineStartByte: Int64; ACharacter: Integer): Int64;

{ LSP (line, character) → 当前 buffer 的 UTF-8 字节偏移；越界按上述规则钳制。 }
function EditorDiagnosticByteOfPosition(const ABuf: TTextBuffer;
  ALine, ACharacter: Integer): Int64;

type
  { 行内可见诊断区间（文件绝对字节，已裁到目标行；L2 underline 消费）。 }
  TEditorDiagnosticSpan = record
    StartByte, EndByte: Int64;
    Severity: TEditorDiagnosticSeverity;
  end;
  TEditorDiagnosticSpanArray = array of TEditorDiagnosticSpan;

  { 位置换算回调：session.editor 的文档是 IInputEditor（无 TTextBuffer 影子），
    用其 LineText/LineStart 适配；store 不持有第二套行表。 }
  TEditorDiagnosticPositionResolver = function(ALine, ACharacter: Integer): Int64
    of object;

type
  { per-URI 诊断组。非线程安全：UI 线程独占（与编辑器影子文档同线程）。 }
  TEditorDiagnosticStore = class
  private
    type
      TGroup = record
        Uri: string;
        Items: TEditorDiagnosticArray;
      end;
  private
    FGroups: array of TGroup;
    FDropped: Int64;
    FMaxPerFile: Integer;
    function GroupIndex(const AUri: string): Integer;
    procedure ReplaceGroup(const AUri: string;
      const AItems: TEditorDiagnosticArray);
    procedure RemoveGroup(AIndex: Integer);
    { 解析 params → uri + 未映射字节的诊断组；AOnlyUri 非空时 uri 不等即
      False（不产生任何副作用）。caps/Dropped 在本函数内收口。 }
    function ParsePublish(const AParamsJson, AOnlyUri: string;
      out AUri: string; out AItems: TEditorDiagnosticArray): Boolean;
  public
    constructor Create(AMaxPerFile: Integer = kEditorDiagnosticMaxPerFile);
    { 解析 publishDiagnostics params 并整组替换该 URI；畸形/缺 uri/
      非数组 → False 且不改旧数据。diagnostics=null/[] → 清除该 URI。 }
    function ApplyPublish(const AParamsJson: string;
      const ABuf: TTextBuffer): Boolean;
    { 同上，位置换算走调用方回调；AOnlyUri 非空时只消费该 URI 的 publish
      （编辑器页只映射自己打开文档，避免用错行表换算别的文件）。 }
    function ApplyPublishEx(const AParamsJson: string; const AOnlyUri: string;
      AResolve: TEditorDiagnosticPositionResolver): Boolean;
    procedure Clear(const AUri: string);
    procedure ClearAll;
    function Count: Integer;
    function FileCount: Integer;
    function FileUri(AIndex: Integer): string;
    function FileDiagnosticCount(AIndex: Integer): Integer;
    function FileDiagnostic(AIndex, AItemIndex: Integer): TEditorDiagnostic;
    { 扁平读取（组序 + 组内序）。注意：逐条 Get 为 O(n) 定位；批量消费者
      （问题面板等）应使用 FileCount/FileUri/FileDiagnosticCount/
      FileDiagnostic 按组遍历，避免 O(n²)。 }
    function Get(AIndex: Integer): TEditorDiagnostic;
    function CountBySeverity(ASeverity: TEditorDiagnosticSeverity): Integer;
    { 该 LSP 行（诊断 start line）的最高严重度；无 → False。gutter sign 用。 }
    function LineSign(const AUri: string; ALine: Integer;
      out ASeverity: TEditorDiagnosticSeverity): Boolean;
    { 与 [ALineStartByte, ALineEndByte) 相交的诊断区间（裁到行窗、按发布序；
      零宽诊断在该行内扩为 1 字节；同严重度相邻/重叠区间合并）。复用
      ASpans 容量，稳态零分配；返回区间数。 }
    function LineSpansInto(const AUri: string;
      ALineStartByte, ALineEndByte: Int64;
      var ASpans: TEditorDiagnosticSpanArray): Integer;
    { 累计因 per-file 帽丢弃的条数（ClearAll 归零）。 }
    property Dropped: Int64 read FDropped;
    property MaxPerFile: Integer read FMaxPerFile;
  end;

implementation

function JsonText(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

{ LSP line/character 是 Int64（JSON number），本模型字段是 Integer。
  直接 Integer(AsInt) 会在 >2^31 时回绕（如 2^32 → 0），把一条越界诊断
  静默映射到第 0 行。饱和钳到 [0, High(Integer)]：越界大值交给
  EditorDiagnosticByteOfPosition 钳到文末，负数/畸形值归 0（core AsInt
  对无效值已返回 0），全程 fail-soft。 }
function ClampLspCoord(const AV: TJsonValue): Integer;
var
  L: Int64;
begin
  L := AV.AsInt;
  if L <= 0 then
    Exit(0);
  if L > High(Integer) then
    Exit(High(Integer));
  Result := Integer(L);
end;

function EditorDiagnosticSeverityOfLsp(
  AValue: Int64): TEditorDiagnosticSeverity;
begin
  case AValue of
    1: Result := edsError;
    2: Result := edsWarning;
    4: Result := edsHint;
  else
    Result := edsInformation;
  end;
end;

function EditorDiagnosticSeverityName(
  ASeverity: TEditorDiagnosticSeverity): string;
begin
  case ASeverity of
    edsError: Result := 'error';
    edsWarning: Result := 'warning';
    edsInformation: Result := 'information';
  else
    Result := 'hint';
  end;
end;

function EditorDiagnosticSeverityRank(
  ASeverity: TEditorDiagnosticSeverity): Integer;
begin
  Result := Ord(ASeverity);
end;

function EditorDiagnosticSeveritySign(
  ASeverity: TEditorDiagnosticSeverity): AnsiChar;
begin
  case ASeverity of
    edsError: Result := 'E';
    edsWarning: Result := 'W';
    edsInformation: Result := 'I';
  else
    Result := 'H';
  end;
end;

function EditorDiagnosticByteOfLineText(const ALineText: string;
  ALineStartByte: Int64; ACharacter: Integer): Int64;
var
  LLen, LI, LStep, LB, LUnits: Integer;
begin
  if ACharacter < 0 then
    ACharacter := 0;
  LLen := System.Length(ALineText);
  LI := 1;
  LUnits := 0;
  { character 是 UTF-16 code units：1-3 字节码位算 1，4 字节码位算 2。 }
  while (LI <= LLen) and (LUnits < ACharacter) do
  begin
    LB := Ord(ALineText[LI]);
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
    if LI + LStep - 1 > LLen then
      LStep := 1; { 非法尾字节：按单字节兜底，不越界 }
    if LStep = 4 then
      Inc(LUnits, 2)
    else
      Inc(LUnits);
    Inc(LI, LStep);
  end;
  Result := ALineStartByte + Int64(LI - 1);
end;

function EditorDiagnosticByteOfPosition(const ABuf: TTextBuffer;
  ALine, ACharacter: Integer): Int64;
begin
  if ABuf = nil then
    Exit(0);
  if ALine < 0 then
    ALine := 0;
  if ALine >= ABuf.LineCount then
    Exit(ABuf.ByteLen);
  Result := EditorDiagnosticByteOfLineText(ABuf.LineText(ALine),
    ABuf.LineStart(ALine), ACharacter);
end;

constructor TEditorDiagnosticStore.Create(AMaxPerFile: Integer);
begin
  inherited Create;
  FGroups := nil;
  FDropped := 0;
  if AMaxPerFile < 1 then
    FMaxPerFile := kEditorDiagnosticMaxPerFile
  else
    FMaxPerFile := AMaxPerFile;
end;

function TEditorDiagnosticStore.GroupIndex(const AUri: string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.High(FGroups) do
    if FGroups[LI].Uri = AUri then
      Exit(LI);
  Result := -1;
end;

procedure TEditorDiagnosticStore.ReplaceGroup(const AUri: string;
  const AItems: TEditorDiagnosticArray);
var
  LI: Integer;
begin
  LI := GroupIndex(AUri);
  if System.Length(AItems) = 0 then
  begin
    if LI >= 0 then
      RemoveGroup(LI);
    Exit;
  end;
  if LI < 0 then
  begin
    SetLength(FGroups, System.Length(FGroups) + 1);
    LI := System.High(FGroups);
    FGroups[LI].Uri := AUri;
  end;
  FGroups[LI].Items := AItems;
end;

procedure TEditorDiagnosticStore.RemoveGroup(AIndex: Integer);
var
  LI: Integer;
begin
  for LI := AIndex to System.High(FGroups) - 1 do
    FGroups[LI] := FGroups[LI + 1];
  SetLength(FGroups, System.Length(FGroups) - 1);
end;

function TEditorDiagnosticStore.ParsePublish(const AParamsJson,
  AOnlyUri: string; out AUri: string; out AItems: TEditorDiagnosticArray): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LArr, LItem, LRange, LStart, LEnd, LCode: TJsonValue;
  LSeen, LCount: Integer;
  LN: UInt32;
  LD: TEditorDiagnostic;
begin
  Result := False;
  AUri := '';
  AItems := nil;
  if AParamsJson = '' then
    Exit;
  LDoc := JsonParse(AParamsJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  AUri := JsonText(LRoot.ObjectGet('uri'));
  if AUri = '' then
    Exit;
  { URI 过滤先于建组：非本文件的 publish 不产生任何副作用（含 Dropped）。 }
  if (AOnlyUri <> '') and (AUri <> AOnlyUri) then
    Exit;
  LArr := LRoot.ObjectGet('diagnostics');
  { 缺字段与显式 null 必须区分：core 的无效哨兵 IsNull 也为 True，
    故先判 IsValid（缺字段直接拒绝），再判 null（= 清除该 URI）。 }
  if not LArr.IsValid then
    Exit;
  if LArr.IsNull then
    Exit(True);                          { null = 清除该 URI }
  if not LArr.IsArray then
    Exit;

  LN := LArr.ArrayLen;
  LCount := 0;
  LSeen := 0;
  { core 单源：ArrayGet(I) 每次从表头走 → index 循环 O(n^2)；
    ArrayFirst/ArrayNext 每步只走一条兄弟链 → O(n)。这是
    nextpas.core.json.value 明确给出的顺序遍历契约，直接复用不再造索引循环。 }
  LItem := LArr.ArrayFirst;
  while LItem.IsValid do
  begin
    if LItem.IsObject then
    begin
      if LCount >= FMaxPerFile then
      begin
        { 与原 index 循环同源：从当前元素到数组末尾的元素数计入 Dropped。 }
        Inc(FDropped, Int64(LN) - LSeen);
        Break;
      end;
      LD := Default(TEditorDiagnostic);
      LD.Uri := AUri;
      LD.Severity := edsInformation;
      { core 无效值对所有 accessor fail-soft（缺字段返回 AsInt=0 / AsStr=
        空 / IsObject=False 的无效哨兵），故无需 ObjectHas + ObjectGet 双查，
        每字段只做一次查找。 }
      LRange := LItem.ObjectGet('range');
      if LRange.IsObject then
      begin
        LStart := LRange.ObjectGet('start');
        if LStart.IsObject then
        begin
          LD.StartLine := ClampLspCoord(LStart.ObjectGet('line'));
          LD.StartCharacter := ClampLspCoord(LStart.ObjectGet('character'));
        end;
        LEnd := LRange.ObjectGet('end');
        if LEnd.IsObject then
        begin
          LD.EndLine := ClampLspCoord(LEnd.ObjectGet('line'));
          LD.EndCharacter := ClampLspCoord(LEnd.ObjectGet('character'));
        end;
      end;
      if LD.EndLine < LD.StartLine then
        LD.EndLine := LD.StartLine;
      LD.Severity := EditorDiagnosticSeverityOfLsp(
        LItem.ObjectGet('severity').AsInt);
      LD.Message := JsonText(LItem.ObjectGet('message'));
      LD.Source := JsonText(LItem.ObjectGet('source'));
      LCode := LItem.ObjectGet('code');
      if LCode.IsInt then
        LD.Code := IntToStr(LCode.AsInt)
      else if LCode.IsStr then
        LD.Code := LCode.AsStr.ToString;
      SetLength(AItems, LCount + 1);
      AItems[LCount] := LD;
      Inc(LCount);
    end;
    Inc(LSeen);
    LItem := LItem.ArrayNext;
  end;
  Result := True;
end;

function TEditorDiagnosticStore.ApplyPublish(const AParamsJson: string;
  const ABuf: TTextBuffer): Boolean;
var
  LUri: string;
  LItems: TEditorDiagnosticArray;
  LI: Integer;
begin
  if not ParsePublish(AParamsJson, '', LUri, LItems) then
    Exit(False);
  for LI := 0 to System.High(LItems) do
  begin
    LItems[LI].StartByte := EditorDiagnosticByteOfPosition(ABuf,
      LItems[LI].StartLine, LItems[LI].StartCharacter);
    LItems[LI].EndByte := EditorDiagnosticByteOfPosition(ABuf,
      LItems[LI].EndLine, LItems[LI].EndCharacter);
    if LItems[LI].EndByte < LItems[LI].StartByte then
      LItems[LI].EndByte := LItems[LI].StartByte;
  end;
  ReplaceGroup(LUri, LItems);
  Result := True;
end;

function TEditorDiagnosticStore.ApplyPublishEx(const AParamsJson: string;
  const AOnlyUri: string;
  AResolve: TEditorDiagnosticPositionResolver): Boolean;
var
  LUri: string;
  LItems: TEditorDiagnosticArray;
  LI: Integer;
begin
  if not ParsePublish(AParamsJson, AOnlyUri, LUri, LItems) then
    Exit(False);
  if Assigned(AResolve) then
    for LI := 0 to System.High(LItems) do
    begin
      LItems[LI].StartByte := AResolve(LItems[LI].StartLine,
        LItems[LI].StartCharacter);
      LItems[LI].EndByte := AResolve(LItems[LI].EndLine,
        LItems[LI].EndCharacter);
      if LItems[LI].EndByte < LItems[LI].StartByte then
        LItems[LI].EndByte := LItems[LI].StartByte;
    end;
  ReplaceGroup(LUri, LItems);
  Result := True;
end;

procedure TEditorDiagnosticStore.Clear(const AUri: string);
var
  LI: Integer;
begin
  LI := GroupIndex(AUri);
  if LI >= 0 then
    RemoveGroup(LI);
end;

procedure TEditorDiagnosticStore.ClearAll;
begin
  FGroups := nil;
  FDropped := 0;
end;

function TEditorDiagnosticStore.Count: Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.High(FGroups) do
    Inc(Result, System.Length(FGroups[LI].Items));
end;

function TEditorDiagnosticStore.FileCount: Integer;
begin
  Result := System.Length(FGroups);
end;

function TEditorDiagnosticStore.FileUri(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FGroups)) then
    Result := FGroups[AIndex].Uri
  else
    Result := '';
end;

function TEditorDiagnosticStore.FileDiagnosticCount(AIndex: Integer): Integer;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FGroups)) then
    Result := System.Length(FGroups[AIndex].Items)
  else
    Result := 0;
end;

function TEditorDiagnosticStore.FileDiagnostic(AIndex,
  AItemIndex: Integer): TEditorDiagnostic;
begin
  if (AIndex >= 0) and (AIndex < System.Length(FGroups)) and
    (AItemIndex >= 0) and
    (AItemIndex < System.Length(FGroups[AIndex].Items)) then
    Result := FGroups[AIndex].Items[AItemIndex]
  else
    Result := Default(TEditorDiagnostic);
end;

function TEditorDiagnosticStore.Get(AIndex: Integer): TEditorDiagnostic;
var
  LI, LJ, LSeen: Integer;
begin
  Result := Default(TEditorDiagnostic);
  if AIndex < 0 then
    Exit;
  LSeen := 0;
  for LI := 0 to System.High(FGroups) do
    for LJ := 0 to System.High(FGroups[LI].Items) do
    begin
      if LSeen = AIndex then
        Exit(FGroups[LI].Items[LJ]);
      Inc(LSeen);
    end;
end;

function TEditorDiagnosticStore.CountBySeverity(
  ASeverity: TEditorDiagnosticSeverity): Integer;
var
  LI, LJ: Integer;
begin
  Result := 0;
  for LI := 0 to System.High(FGroups) do
    for LJ := 0 to System.High(FGroups[LI].Items) do
      if FGroups[LI].Items[LJ].Severity = ASeverity then
        Inc(Result);
end;

function TEditorDiagnosticStore.LineSign(const AUri: string; ALine: Integer;
  out ASeverity: TEditorDiagnosticSeverity): Boolean;
var
  LI, LJ, LBest: Integer;
begin
  Result := False;
  ASeverity := edsHint;
  LI := GroupIndex(AUri);
  if LI < 0 then
    Exit;
  LBest := High(Integer);
  for LJ := 0 to System.High(FGroups[LI].Items) do
    if (FGroups[LI].Items[LJ].StartLine = ALine) and
      (EditorDiagnosticSeverityRank(FGroups[LI].Items[LJ].Severity) < LBest) then
    begin
      LBest := EditorDiagnosticSeverityRank(FGroups[LI].Items[LJ].Severity);
      ASeverity := FGroups[LI].Items[LJ].Severity;
      Result := True;
    end;
end;

function TEditorDiagnosticStore.LineSpansInto(const AUri: string;
  ALineStartByte, ALineEndByte: Int64;
  var ASpans: TEditorDiagnosticSpanArray): Integer;
var
  LG, LI, LCount: Integer;
  LFrom, LTo: Int64;
begin
  Result := 0;
  if ALineEndByte < ALineStartByte then
    Exit;
  LG := GroupIndex(AUri);
  if LG < 0 then
    Exit;
  LCount := 0;
  for LI := 0 to System.High(FGroups[LG].Items) do
  begin
    LFrom := FGroups[LG].Items[LI].StartByte;
    if LFrom < ALineStartByte then
      LFrom := ALineStartByte;
    LTo := FGroups[LG].Items[LI].EndByte;
    if LTo > ALineEndByte then
      LTo := ALineEndByte;
    if LTo <= LFrom then
    begin
      { 零宽诊断：行内点 → 扩 1 字节；行尾/行外不画（下一行行首也不重复）。 }
      if (FGroups[LG].Items[LI].StartByte =
        FGroups[LG].Items[LI].EndByte) and
        (FGroups[LG].Items[LI].StartByte >= ALineStartByte) and
        (FGroups[LG].Items[LI].StartByte < ALineEndByte) then
        LTo := LFrom + 1
      else
        Continue;
    end;
    if (LCount > 0) and
      (ASpans[LCount - 1].Severity = FGroups[LG].Items[LI].Severity) and
      (LFrom <= ASpans[LCount - 1].EndByte) and
      (LTo >= ASpans[LCount - 1].StartByte) then
    begin
      if LFrom < ASpans[LCount - 1].StartByte then
        ASpans[LCount - 1].StartByte := LFrom;
      if LTo > ASpans[LCount - 1].EndByte then
        ASpans[LCount - 1].EndByte := LTo;
    end
    else
    begin
      if System.Length(ASpans) <= LCount then
        System.SetLength(ASpans, LCount + 8);
      ASpans[LCount].StartByte := LFrom;
      ASpans[LCount].EndByte := LTo;
      ASpans[LCount].Severity := FGroups[LG].Items[LI].Severity;
      Inc(LCount);
    end;
  end;
  Result := LCount;
end;

end.
