unit code888.tui.editor.diagnostics;

{**
 * editor.diagnostics — 编辑器诊断纯模型（T6.2 L1，layer 4，零 IO/线程）。
 *
 * 只做「LSP publishDiagnostics params → 编辑器可消费记录」：
 *   · 解析 `textDocument/publishDiagnostics` 的 params（uri + diagnostics 数组）；
 *   · 每条保留 LSP 原始 line/character（0-based、UTF-16 code units）与
 *     由 TTextBuffer 换算出的 UTF-8 字节 StartByte/EndByte（跨行 range）；
 *   · severity 1..4 → edsError/Warning/Information/Hint；message/source/code；
 *   · per-URI **整组替换**（LSP 语义：publish 是该文档当前全量诊断），空数组
 *     即清除；per-file 帽 + 累计 Dropped，防诊断洪泛无限增长。
 *
 * 不渲染、不碰 marks、不轮询端口：marks/underline/问题面板在后续 L2/L3；
 * 本单元零 code888 依赖，可被 session.editor / 面板 / 门测直接复用。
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
 *     不造第二套解析器或行表；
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

{ LSP (line, character) → 当前 buffer 的 UTF-8 字节偏移；越界按上述规则钳制。 }
function EditorDiagnosticByteOfPosition(const ABuf: TTextBuffer;
  ALine, ACharacter: Integer): Int64;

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
  public
    constructor Create(AMaxPerFile: Integer = kEditorDiagnosticMaxPerFile);
    { 解析 publishDiagnostics params 并整组替换该 URI；畸形/缺 uri/
      非数组 → False 且不改旧数据。diagnostics=null/[] → 清除该 URI。 }
    function ApplyPublish(const AParamsJson: string;
      const ABuf: TTextBuffer): Boolean;
    procedure Clear(const AUri: string);
    procedure ClearAll;
    function Count: Integer;
    function FileCount: Integer;
    function FileUri(AIndex: Integer): string;
    function FileDiagnosticCount(AIndex: Integer): Integer;
    function FileDiagnostic(AIndex, AItemIndex: Integer): TEditorDiagnostic;
    { 扁平读取（组序 + 组内序；O(组数) 定位，组数=打开文件数）。 }
    function Get(AIndex: Integer): TEditorDiagnostic;
    function CountBySeverity(ASeverity: TEditorDiagnosticSeverity): Integer;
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

function EditorDiagnosticByteOfPosition(const ABuf: TTextBuffer;
  ALine, ACharacter: Integer): Int64;
var
  LText: string;
  LLen, LI, LStep, LB, LUnits: Integer;
begin
  if ABuf = nil then
    Exit(0);
  if ALine < 0 then
    ALine := 0;
  if ALine >= ABuf.LineCount then
    Exit(ABuf.ByteLen);
  LText := ABuf.LineText(ALine);
  LLen := System.Length(LText);
  LI := 1;
  LUnits := 0;
  { character 是 UTF-16 code units：1-3 字节码位算 1，4 字节码位算 2。 }
  while (LI <= LLen) and (LUnits < ACharacter) do
  begin
    LB := Ord(LText[LI]);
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
  Result := ABuf.LineStart(ALine) + Int64(LI - 1);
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

function TEditorDiagnosticStore.ApplyPublish(const AParamsJson: string;
  const ABuf: TTextBuffer): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LArr, LItem, LRange, LStart, LEnd, LCode: TJsonValue;
  LUri: string;
  LItems: TEditorDiagnosticArray;
  LI, LCount: Integer;
  LN: UInt32;
  LD: TEditorDiagnostic;
begin
  Result := False;
  if AParamsJson = '' then
    Exit;
  LDoc := JsonParse(AParamsJson);
  if LDoc.HasError or (not LDoc.Root.IsObject) then
    Exit;
  LRoot := LDoc.Root;
  if not LRoot.ObjectHas('uri') then
    Exit;
  LUri := JsonText(LRoot.ObjectGet('uri'));
  if LUri = '' then
    Exit;
  if not LRoot.ObjectHas('diagnostics') then
    Exit;
  LArr := LRoot.ObjectGet('diagnostics');
  if LArr.IsNull then
  begin
    ReplaceGroup(LUri, nil);
    Exit(True);
  end;
  if not LArr.IsArray then
    Exit;

  LItems := nil;
  LN := LArr.ArrayLen;
  LCount := 0;
  for LI := 0 to Integer(LN) - 1 do
  begin
    LItem := LArr.ArrayGet(UInt32(LI));
    if not LItem.IsObject then
      Continue;
    if LCount >= FMaxPerFile then
    begin
      Inc(FDropped, Int64(LN) - LI);
      Break;
    end;
    LD := Default(TEditorDiagnostic);
    LD.Uri := LUri;
    LD.Severity := edsInformation;
    if LItem.ObjectHas('range') then
    begin
      LRange := LItem.ObjectGet('range');
      if LRange.IsObject then
      begin
        if LRange.ObjectHas('start') then
        begin
          LStart := LRange.ObjectGet('start');
          if LStart.IsObject then
          begin
            if LStart.ObjectHas('line') then
              LD.StartLine := Integer(LStart.ObjectGet('line').AsInt);
            if LStart.ObjectHas('character') then
              LD.StartCharacter :=
                Integer(LStart.ObjectGet('character').AsInt);
          end;
        end;
        if LRange.ObjectHas('end') then
        begin
          LEnd := LRange.ObjectGet('end');
          if LEnd.IsObject then
          begin
            if LEnd.ObjectHas('line') then
              LD.EndLine := Integer(LEnd.ObjectGet('line').AsInt);
            if LEnd.ObjectHas('character') then
              LD.EndCharacter := Integer(LEnd.ObjectGet('character').AsInt);
          end;
        end;
      end;
    end;
    if LD.StartLine < 0 then
      LD.StartLine := 0;
    if LD.StartCharacter < 0 then
      LD.StartCharacter := 0;
    if LD.EndLine < LD.StartLine then
      LD.EndLine := LD.StartLine;
    if LD.EndCharacter < 0 then
      LD.EndCharacter := 0;
    if LItem.ObjectHas('severity') then
      LD.Severity := EditorDiagnosticSeverityOfLsp(
        LItem.ObjectGet('severity').AsInt);
    if LItem.ObjectHas('message') then
      LD.Message := JsonText(LItem.ObjectGet('message'));
    if LItem.ObjectHas('source') then
      LD.Source := JsonText(LItem.ObjectGet('source'));
    if LItem.ObjectHas('code') then
    begin
      LCode := LItem.ObjectGet('code');
      if LCode.IsInt then
        LD.Code := IntToStr(LCode.AsInt)
      else if LCode.IsStr then
        LD.Code := LCode.AsStr.ToString;
    end;
    LD.StartByte := EditorDiagnosticByteOfPosition(ABuf, LD.StartLine,
      LD.StartCharacter);
    LD.EndByte := EditorDiagnosticByteOfPosition(ABuf, LD.EndLine,
      LD.EndCharacter);
    if LD.EndByte < LD.StartByte then
      LD.EndByte := LD.StartByte;
    SetLength(LItems, LCount + 1);
    LItems[LCount] := LD;
    Inc(LCount);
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

end.
