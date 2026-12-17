unit code888.runtime.workflow.spec;

{**
 * K11 workflow 规格装载（T-31 / G-14 可达性接线）。
 *
 * 单源形状：`<repo>/.code888/workflows/<name>.json`
 *   { "name": "<name>", "description": "<text>", "phases": [
 *       { "title": "<text>", "detail": "<text>" } ] }
 *
 * 语义边界：
 *   - 本单元只做发现/读取/字段校验，不执行、不落轨、不碰 session；
 *   - 字段严格白名单（拼错字段即红，不静默丢弃）；
 *   - 文件基名必须等于声明的 name（run <name> 的查找键唯一）；
 *   - 全部错误具名（路径/字段/下标），供 CLI 原文输出；
 *   - 单文件读取上限 kWorkflowSpecMaxBytes，防误读大文件；
 *   - `WorkflowValidateMeta`（runtime.workflow）是内容/禁令/Phase 数单源，
 *     本单元不复制第二套校验。
 *
 * 性能：list 仅 stat + 读小 JSON；无目录时零文件读取。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.version,
  code888.runtime.workflow;

const
  { 规格目录（相对仓库根；PathJoin 拼接，不写死分隔符） }
  kWorkflowSpecDirRel = '.code888/workflows';
  kWorkflowSpecExt = '.json';
  { 单文件字节帽（workflow 规格是声明式小文本；256 KiB 已远超合理上限） }
  kWorkflowSpecMaxBytes = SizeUInt(256) * 1024;
  { 单次发现文件数帽（防异常目录拖垮 list；按文件名排序后取前 N） }
  kWorkflowSpecMaxFiles = 256;
  kWorkflowSpecNameMaxLen = 128;

  { 空目录展示行（CLI/TUI 共词） }
  kWorkflowNoSpecsText = 'no workflows';

  { 错误文本单源（CLI/TUI/门测同词） }
  kWorkflowSpecNotFoundPrefix = 'workflow spec not found: ';
  kWorkflowSpecNotFilePrefix = 'workflow spec is not a file: ';
  kWorkflowSpecTooLargePrefix = 'workflow spec too large: ';
  kWorkflowSpecInvalidJsonPrefix = 'workflow spec invalid JSON: ';
  kWorkflowSpecNotObjectText = 'workflow spec must be a JSON object';
  kWorkflowSpecUnknownFieldPrefix = 'workflow spec unknown field "';
  kWorkflowSpecAllowedHint = '" (allowed: "name", "description", "phases")';
  kWorkflowSpecNameText =
    'workflow spec name must be a non-empty string';
  kWorkflowSpecDescriptionText =
    'workflow spec description must be a string';
  kWorkflowSpecPhasesText =
    'workflow spec phases must be a non-empty array';
  kWorkflowSpecPhaseObjectPrefix = 'workflow spec phase ';
  kWorkflowSpecPhaseObjectSuffix = ' must be a JSON object';
  { 拼错字段是这条错误最常见的成因（实测用户写 "prompt" 而非 "detail"）。
    只报「unknown field」等于让人猜——必须同时给出合法字段，否则用户只能去
    读源码。UX-23「无用户级示例」的另一半就是这个可发现性问题。 }
  kWorkflowSpecPhaseAllowedHint = '" (allowed: "title", "detail")';
  kWorkflowSpecPhaseUnknownSuffix = ' unknown field "';
  kWorkflowSpecPhaseTitleSuffix = ' title must be a non-empty string';
  kWorkflowSpecPhaseDetailSuffix = ' detail must be a string';
  kWorkflowSpecNameMismatchPrefix = 'workflow spec name mismatch: file "';
  kWorkflowSpecNameMismatchMid = '" declares "';
  kWorkflowSpecNameMismatchSuffix = '"';
  kWorkflowSpecBadNameText =
    'workflow name must be a plain file stem (A-Z a-z 0-9 _ - .; no path)';

type
  TWorkflowSpecInfo = record
    Name: string;
    Path: string;
    Valid: Boolean;
    PhaseCount: Integer;
    Error: string;
  end;
  TWorkflowSpecInfoArray = array of TWorkflowSpecInfo;

{ 目录/路径（纯函数） }
function WorkflowSpecDir(const ARoot: string): string;
function WorkflowSpecPath(const ARoot, AName: string): string;
function WorkflowSpecNameValid(const AName: string): Boolean;

{ 读取 + 字段校验 + WorkflowValidateMeta；不检查文件名/name 一致。 }
function LoadWorkflowSpec(const APath: string; out AMeta: TWorkflowMeta;
  out AErr: string): Boolean;

{ 按仓库根 + 名称装载，并强制文件基名 == 声明 name。APath 回填绝对路径。 }
function LoadWorkflowSpecByName(const ARoot, AName: string;
  out AMeta: TWorkflowMeta; out APath, AErr: string): Boolean;

{ 发现：按 name 升序；坏文件保留为 Valid=False 并带具名 Error。 }
function DiscoverWorkflowSpecs(const ARoot: string): TWorkflowSpecInfoArray;

{ 展示行（plain）：`<name> phases=<N> <path>` / `! <file> invalid: <err>` }
function WorkflowSpecListLine(const AInfo: TWorkflowSpecInfo): string;

implementation

uses
  nextpas.core.fs.base;

function WorkflowSpecDir(const ARoot: string): string;
begin
  Result := PathJoin(ARoot, kWorkflowSpecDirRel);
end;

function WorkflowSpecPath(const ARoot, AName: string): string;
begin
  Result := PathJoin(WorkflowSpecDir(ARoot), AName + kWorkflowSpecExt);
end;

function WorkflowSpecNameValid(const AName: string): Boolean;
var
  I: Integer;
  C: Char;
begin
  Result := False;
  if (AName = '') or (Length(AName) > kWorkflowSpecNameMaxLen) then
    Exit;
  if (AName = '.') or (AName = '..') then
    Exit;
  if AName[1] = '.' then
    Exit;
  for I := 1 to Length(AName) do
  begin
    C := AName[I];
    if (C in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.']) then
      Continue;
    Exit;
  end;
  { 点号只允许作内部分隔（已禁首点；禁 '..' 防路径歧义） }
  Result := Pos('..', AName) = 0;
end;

function LoadWorkflowSpec(const APath: string; out AMeta: TWorkflowMeta;
  out AErr: string): Boolean;
var
  LText, LName, LField: string;
  Doc: IJsonDocument;
  Root, Phases, Item, V: TJsonValue;
  I, N: Integer;

  function FieldAllowed(const AName: string): Boolean;
  begin
    Result := (AName = 'name') or (AName = 'description') or
      (AName = 'phases');
  end;

  function PhaseFieldAllowed(const AName: string): Boolean;
  begin
    Result := (AName = 'title') or (AName = 'detail');
  end;

begin
  Result := False;
  AMeta := Default(TWorkflowMeta);
  AErr := '';
  if not Exists(APath) then
  begin
    AErr := kWorkflowSpecNotFoundPrefix + APath;
    Exit;
  end;
  if not IsFile(APath) then
  begin
    AErr := kWorkflowSpecNotFilePrefix + APath;
    Exit;
  end;
  if not TryReadFileText(APath, LText, kWorkflowSpecMaxBytes) then
  begin
    AErr := kWorkflowSpecTooLargePrefix + APath;
    Exit;
  end;
  Doc := JsonParse(LText);
  if Doc.HasError then
  begin
    AErr := kWorkflowSpecInvalidJsonPrefix + Doc.Error.Message.ToString;
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := kWorkflowSpecNotObjectText;
    Exit;
  end;
  for I := 0 to Integer(Root.ObjectLen) - 1 do
  begin
    LField := Root.ObjectKeyAt(UInt32(I)).ToString;
    if not FieldAllowed(LField) then
    begin
      AErr := kWorkflowSpecUnknownFieldPrefix + LField + kWorkflowSpecAllowedHint;
      Exit;
    end;
  end;
  V := Root.Get('name');
  if (not V.IsValid) or (not V.IsStr) or (Trim(V.AsStr.ToString) = '') then
  begin
    AErr := kWorkflowSpecNameText;
    Exit;
  end;
  AMeta.Name := Trim(V.AsStr.ToString);
  V := Root.Get('description');
  if V.IsValid then
  begin
    if not V.IsStr then
    begin
      AErr := kWorkflowSpecDescriptionText;
      Exit;
    end;
    AMeta.Description := V.AsStr.ToString;
  end;
  Phases := Root.Get('phases');
  if (not Phases.IsValid) or (not Phases.IsArray) or
    (Phases.ArrayLen = 0) then
  begin
    AErr := kWorkflowSpecPhasesText;
    Exit;
  end;
  if Integer(Phases.ArrayLen) > CODE888_WORKFLOW_MAX_PHASES then
  begin
    AErr := kWorkflowTooManyPhasesText;
    Exit;
  end;
  N := 0;
  Item := Phases.ArrayFirst;
  while Item.IsValid do
  begin
    if not Item.IsObject then
    begin
      AErr := kWorkflowSpecPhaseObjectPrefix + IntToStr(N) +
        kWorkflowSpecPhaseObjectSuffix;
      Exit;
    end;
    for I := 0 to Integer(Item.ObjectLen) - 1 do
    begin
      LField := Item.ObjectKeyAt(UInt32(I)).ToString;
      if not PhaseFieldAllowed(LField) then
      begin
        AErr := kWorkflowSpecPhaseObjectPrefix + IntToStr(N) +
          kWorkflowSpecPhaseUnknownSuffix + LField + kWorkflowSpecPhaseAllowedHint;
        Exit;
      end;
    end;
    V := Item.Get('title');
    if (not V.IsValid) or (not V.IsStr) or (Trim(V.AsStr.ToString) = '') then
    begin
      AErr := kWorkflowSpecPhaseObjectPrefix + IntToStr(N) +
        kWorkflowSpecPhaseTitleSuffix;
      Exit;
    end;
    LName := V.AsStr.ToString;
    V := Item.Get('detail');
    SetLength(AMeta.Phases, N + 1);
    AMeta.Phases[N].Title := LName;
    AMeta.Phases[N].Detail := '';
    if V.IsValid then
    begin
      if not V.IsStr then
      begin
        AErr := kWorkflowSpecPhaseObjectPrefix + IntToStr(N) +
          kWorkflowSpecPhaseDetailSuffix;
        Exit;
      end;
      AMeta.Phases[N].Detail := V.AsStr.ToString;
    end;
    Inc(N);
    Item := Item.ArrayNext;
  end;
  { 内容/禁令/上限单源（runtime.workflow）；本单元不复制第二套。 }
  if not WorkflowValidateMeta(AMeta, AErr) then
    Exit;
  Result := True;
end;

function LoadWorkflowSpecByName(const ARoot, AName: string;
  out AMeta: TWorkflowMeta; out APath, AErr: string): Boolean;
begin
  Result := False;
  AMeta := Default(TWorkflowMeta);
  APath := '';
  AErr := '';
  if not WorkflowSpecNameValid(AName) then
  begin
    AErr := kWorkflowSpecBadNameText;
    Exit;
  end;
  APath := WorkflowSpecPath(ARoot, AName);
  if not LoadWorkflowSpec(APath, AMeta, AErr) then
    Exit;
  if AMeta.Name <> AName then
  begin
    AErr := kWorkflowSpecNameMismatchPrefix + AName + kWorkflowSpecNameMismatchMid +
      AMeta.Name + kWorkflowSpecNameMismatchSuffix;
    Exit;
  end;
  Result := True;
end;

procedure SortInfos(var AInfos: TWorkflowSpecInfoArray);
var
  I, J: Integer;
  Tmp: TWorkflowSpecInfo;
begin
  { 插入排序：文件数受 kWorkflowSpecMaxFiles 约束，稳定且零额外分配。 }
  for I := 1 to High(AInfos) do
  begin
    Tmp := AInfos[I];
    J := I - 1;
    while (J >= 0) and (AInfos[J].Name > Tmp.Name) do
    begin
      AInfos[J + 1] := AInfos[J];
      Dec(J);
    end;
    AInfos[J + 1] := Tmp;
  end;
end;

function DiscoverWorkflowSpecs(const ARoot: string): TWorkflowSpecInfoArray;
var
  LDir, LFile, LErr: string;
  LEntries: TDirEntryArray;
  LNames: TStringArray;
  LInfo: TWorkflowSpecInfo;
  LMeta: TWorkflowMeta;
  I, J, N: Integer;
  LTmp: string;
begin
  Result := nil;
  LDir := WorkflowSpecDir(ARoot);
  if not IsDir(LDir) then
    Exit;
  LEntries := ReadDir(LDir);
  LNames := nil;
  for I := 0 to High(LEntries) do
  begin
    if LEntries[I].IsDir then
      Continue;
    LFile := LEntries[I].Name;
    if LowerCase(PathExt(LFile)) <> kWorkflowSpecExt then
      Continue;
    N := Length(LNames);
    SetLength(LNames, N + 1);
    LNames[N] := LFile;
  end;
  { 文件名排序先于截断：上限行为确定，不随目录枚举顺序漂移。 }
  for I := 1 to High(LNames) do
  begin
    LTmp := LNames[I];
    J := I - 1;
    while (J >= 0) and (LNames[J] > LTmp) do
    begin
      LNames[J + 1] := LNames[J];
      Dec(J);
    end;
    LNames[J + 1] := LTmp;
  end;
  if Length(LNames) > kWorkflowSpecMaxFiles then
    SetLength(LNames, kWorkflowSpecMaxFiles);
  for I := 0 to High(LNames) do
  begin
    LInfo := Default(TWorkflowSpecInfo);
    LInfo.Name := PathFileStem(LNames[I]);
    LInfo.Path := PathJoin(LDir, LNames[I]);
    LErr := '';
    if LoadWorkflowSpec(LInfo.Path, LMeta, LErr) then
    begin
      if LMeta.Name = LInfo.Name then
      begin
        LInfo.Valid := True;
        LInfo.PhaseCount := Length(LMeta.Phases);
      end
      else
      begin
        LInfo.Valid := False;
        LInfo.Error := kWorkflowSpecNameMismatchPrefix + LInfo.Name +
          kWorkflowSpecNameMismatchMid + LMeta.Name +
          kWorkflowSpecNameMismatchSuffix;
      end;
    end
    else
    begin
      LInfo.Valid := False;
      LInfo.Error := LErr;
    end;
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := LInfo;
  end;
  if Length(Result) > 1 then
    SortInfos(Result);
end;

function WorkflowSpecListLine(const AInfo: TWorkflowSpecInfo): string;
begin
  if AInfo.Valid then
    Result := AInfo.Name + ' phases=' + IntToStr(AInfo.PhaseCount) + ' ' +
      AInfo.Path
  else
    Result := '! ' + PathBase(AInfo.Path) + ' invalid: ' + AInfo.Error;
end;

end.
