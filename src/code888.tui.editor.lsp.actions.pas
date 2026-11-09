unit code888.tui.editor.lsp.actions;

{**
 * editor.lsp.actions — T6.3 L6a：code action 与格式化结果解析纯叶
 * （layer 4 feature 叶，零 IO/线程/UI）。
 *
 * 职责边界（为什么单独一片）：
 *   · L1 协调器只管请求编排（槽/gen/轮询），不含特性语义；L5 的 edits 叶管
 *     `WorkspaceEdit` → 提案；本叶专管两件 L1/L5 都不覆盖的事：
 *     ① `textDocument/codeAction` 的 `CodeAction[] | Command[]` 列表；
 *     ② `textDocument/formatting` 的裸 `TextEdit[]`。
 *   · 两者共用 `EditorLspApplyTextEdits`（在 lsp.edits）——**不在这里重写
 *     偏移数学**，那是 L5 已验收的单源。
 *
 * code action 的两形（LSP 3.17），本卡只做 `edit` 形：
 *   · CodeAction 形（含 title / kind / diagnostics / edit / isPreferred 字段）
 *     → 可应用（edit 交给 L5 的 `LspParseWorkspaceEdit`）。
 *   · Command 形（含 title / command / arguments 字段）→ **不支持**：执行它要走
 *     `workspace/executeCommand`，本卡明确不做（规划 §3 L6 已记「命令形
 *     留 T6.3b 或 caps 灰显」）。这里仍然**保留可见**（`CanApply=False`）
 *     并给出原因，避免「server 有 action 但用户看不到」的静默。
 *   · `kind` 前缀判定：`source.organizeImports` 单独标出（卡片要求）。
 *
 * 格式化结果两形：
 *   · `TextEdit[]`（标准）→ 交给 `EditorLspApplyTextEdits` 逆序应用。
 *   · `null` / `[]` → 无改动（不是错误；卡片要求「失败 fail-soft」）。
 *   · 畸形 / 顶层 error → `Malformed=True`，调用方不改文。
 *
 * 帽与去重：
 *   · 单次 action 数帽 256（超出截断并置 `Truncated`，与 locations 叶同口径）。
 *   · 同 title+kind 的重复 action 去重（server 偶尔重发）。
 *
 * 不做（显式记账）：
 *   · 不执行 `Command`（无 `workspace/executeCommand`）。
 *   · 不解析 `CodeAction.disabled`（保留字段但本卡不据此灰显）。
 *   · 不做 `source.fixAll` 的批量叠加语义（按单条 action 应用）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.tui.editor.lsp.edits;

const
  { 单次 code action 列表帽：超过即截断并置 Truncated（UI 只滚动视口）。 }
  kEditorLspActionMax = 256;

type
  { 一条 code action（值语义，只读消费）。 }
  TEditorLspAction = record
    Title: string;
    Kind: string;              { LSP kind（可空），如 `quickfix` }
    IsPreferred: Boolean;      { server 推荐优先 }
    CanApply: Boolean;         { True = 有 edit（可应用）；False = Command 形 }
    CannotApplyReason: string; { CanApply=False 时的可见原因（不静默） }
    IsOrganizeImports: Boolean; { kind 以 `source.organizeImports` 开头 }
    HasEdit: Boolean;          { 携带 WorkspaceEdit（供调用方交 L5 解析） }
    EditJson: string;          { 原始 edit 对象 JSON（交 LspParseWorkspaceEdit） }
  end;
  TEditorLspActionArray = array of TEditorLspAction;

  TEditorLspActionList = record
    Items: TEditorLspActionArray;
    Count: Integer;
    Truncated: Boolean;
    Malformed: Boolean;        { 顶层非数组且非 null → 调用方不改文 }
  end;

  { 格式化解析结果。NewText 已算好（可直接 ReplaceContent 落一次事务）。 }
  TEditorLspFormatResult = record
    Ok: Boolean;               { True = 有可应用改动（或确实无改动） }
    Changed: Boolean;          { 文本真的不同（无改动时 False，避免空撤销步） }
    NewText: string;
    EditCount: Integer;
    Malformed: Boolean;        { 畸形/顶层 error → 调用方不改文 }
  end;

{ codeAction 结果 JSON → action 列表。ACurrentUri 供未来 uri 过滤（本卡不用）。 }
function LspParseCodeActions(const AResultJson, ACurrentUri: string;
  out AList: TEditorLspActionList): Boolean;

{ 可见性：有 action。 }
function EditorLspActionsVisible(const AList: TEditorLspActionList): Boolean;

{ 单行显示文：`title` + 可选 kind/「不可应用」标记。 }
function EditorLspActionText(const AList: TEditorLspActionList;
  AIndex: Integer): string;

{ 该 action 是否为 organize imports（卡片要求的快捷入口）。 }
function EditorLspActionIsOrganizeImports(const AList: TEditorLspActionList;
  AIndex: Integer): Boolean;

{ 在列表里找第一个 organize-imports action；无 → -1。 }
function EditorLspFindOrganizeImports(
  const AList: TEditorLspActionList): Integer;

{ formatting 结果 JSON + 当前全文 → 新全文。`Ok=False` 时 ANewText 保持原样
  （畸形 / 越界 / 顶层 error）。`Changed=False` 表示文本确实没变。 }
function LspParseFormatting(const AResultJson, AText: string;
  out AResult: TEditorLspFormatResult): Boolean;

implementation

uses
  nextpas.core.text.conv,
  code888.tui.editor.diagnostics;   { EditorDiagnosticByteOfLineText 单源 }


{ LSP uinteger 落在 JSON number（Int64）。Integer(AsInt) 会在 >2^31 时
  回绕：line=2^32→0 会让格式化编辑静默改到文件开头（直接写回 buffer）。
  饱和钳到 [0, High(Integer)]，越界大值经逐行定位落到文末；负数/畸形
  归 0。与其它 LSP 纯叶同款私有 helper，不跨单元引依赖。 }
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


{ LSP (line, character)（UTF-16 列）→ 全文绝对字节。
  单源：行起点用逐行扫描定位（这里不引入 TTextBuffer——叶保持零 core 行模型
  依赖），行内换算复用 diagnostics 叶的 `EditorDiagnosticByteOfLineText`
  （与 T6.2 诊断、L5 edits 同一口径）。越界按行末/文末钳制。 }
function FormatPositionToByte(const AText: string; APos: TJsonValue): Int64;
var
  LLine, LChar: Integer;
  LRow, LStart: Integer;
  I, LLen: Integer;
begin
  LLine := 0;
  LChar := 0;
  if APos.IsObject then
  begin
    if APos.ObjectHas('line') then
      LLine := ClampLspCoord(APos.ObjectGet('line'));
    if APos.ObjectHas('character') then
      LChar := ClampLspCoord(APos.ObjectGet('character'));
  end;
  if LLine < 0 then
    LLine := 0;
  if LChar < 0 then
    LChar := 0;
  LLen := System.Length(AText);
  { 逐行定位行起点（O(行数)，formatting 结果条数很少，不进热路径）。 }
  LRow := 0;
  LStart := 1;
  I := 1;
  while (I <= LLen) and (LRow < LLine) do
  begin
    if AText[I] = #10 then
    begin
      Inc(LRow);
      LStart := I + 1;
    end;
    Inc(I);
  end;
  if LRow < LLine then
    Exit(LLen);                        { 行号超过文末 → 文末 }
  { 该行文本（不含 EOL）。 }
  I := LStart;
  while (I <= LLen) and (AText[I] <> #10) do
    Inc(I);
  Result := EditorDiagnosticByteOfLineText(
    System.Copy(AText, LStart, I - LStart), Int64(LStart - 1), LChar);
end;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

function StartsWith(const AText, APrefix: string): Boolean;
begin
  Result := (System.Length(AText) >= System.Length(APrefix)) and
    (System.Copy(AText, 1, System.Length(APrefix)) = APrefix);
end;

procedure ResetList(out AList: TEditorLspActionList);
begin
  AList.Items := nil;
  AList.Count := 0;
  AList.Truncated := False;
  AList.Malformed := False;
end;

function LspParseCodeActions(const AResultJson, ACurrentUri: string;
  out AList: TEditorLspActionList): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LItem, LEdit: TJsonValue;
  LI, LN, LScan: Integer;
  LEntry: TEditorLspAction;
  LDup: Boolean;
begin
  ResetList(AList);
  Result := False;
  if AResultJson = '' then
  begin
    AList.Malformed := True;
    Exit;
  end;
  LDoc := JsonParse(AResultJson);
  if LDoc.HasError then
  begin
    AList.Malformed := True;
    Exit;
  end;
  LRoot := LDoc.Root;
  if LRoot.IsNull then
    Exit(True);                        { null = 无 action，合法空 }
  { 兼容 result 字段包裹形（与其它叶同口径）。 }
  if LRoot.IsObject and LRoot.ObjectHas('result') then
    LRoot := LRoot.ObjectGet('result');
  if not LRoot.IsArray then
  begin
    AList.Malformed := True;
    Exit;
  end;
  LN := 0;
  for LI := 0 to Integer(LRoot.ArrayLen) - 1 do
  begin
    if LN >= kEditorLspActionMax then
    begin
      AList.Truncated := True;
      Break;
    end;
    LItem := LRoot.ArrayGet(UInt32(LI));
    if not LItem.IsObject then
      Continue;
    LEntry.Title := JsonStr(LItem.ObjectGet('title'));
    if LEntry.Title = '' then
      Continue;
    LEntry.Kind := JsonStr(LItem.ObjectGet('kind'));
    LEntry.IsPreferred := False;
    if LItem.ObjectHas('isPreferred') and
      LItem.ObjectGet('isPreferred').IsBool then
      LEntry.IsPreferred := LItem.ObjectGet('isPreferred').AsBool;
    LEntry.IsOrganizeImports := StartsWith(LEntry.Kind,
      'source.organizeImports');
    LEntry.HasEdit := False;
    LEntry.EditJson := '';
    LEntry.CanApply := False;
    LEntry.CannotApplyReason := '';
    if LItem.ObjectHas('edit') and LItem.ObjectGet('edit').IsObject then
    begin
      LEdit := LItem.ObjectGet('edit');
      LEntry.HasEdit := True;
      LEntry.CanApply := True;
      LEntry.EditJson := '';           { 由 JsonStringify 在下方一次性填 }
      { 用 core 的序列化把该子对象交回字符串（L5 叶吃 JSON 串）。 }
      LEntry.EditJson := JsonStringify(LEdit);
    end
    else if LItem.ObjectHas('command') then
    begin
      { Command 形：本卡不执行 workspace/executeCommand。保留可见 + 原因。 }
      LEntry.CanApply := False;
      LEntry.CannotApplyReason := '需要执行命令（暂不支持）';
    end
    else
      LEntry.CannotApplyReason := '无可应用的编辑';
    { 同 title+kind 去重（server 偶发重发）。 }
    LDup := False;
    for LScan := 0 to LN - 1 do
      if (AList.Items[LScan].Title = LEntry.Title) and
        (AList.Items[LScan].Kind = LEntry.Kind) then
      begin
        LDup := True;
        Break;
      end;
    if LDup then
      Continue;
    if LN >= System.Length(AList.Items) then
      SetLength(AList.Items, LN + 1);
    AList.Items[LN] := LEntry;
    Inc(LN);
  end;
  AList.Count := LN;
  System.SetLength(AList.Items, LN);
  Result := True;
end;

function EditorLspActionsVisible(const AList: TEditorLspActionList): Boolean;
begin
  Result := (not AList.Malformed) and (AList.Count > 0);
end;

function EditorLspActionText(const AList: TEditorLspActionList;
  AIndex: Integer): string;
begin
  Result := '';
  if (AIndex < 0) or (AIndex >= AList.Count) then
    Exit;
  Result := AList.Items[AIndex].Title;
  if AList.Items[AIndex].Kind <> '' then
    Result := Result + '  [' + AList.Items[AIndex].Kind + ']';
  if AList.Items[AIndex].IsPreferred then
    Result := Result + '  ★';
  if not AList.Items[AIndex].CanApply then
    Result := Result + '  ' + AList.Items[AIndex].CannotApplyReason;
end;

function EditorLspActionIsOrganizeImports(const AList: TEditorLspActionList;
  AIndex: Integer): Boolean;
begin
  Result := (AIndex >= 0) and (AIndex < AList.Count) and
    AList.Items[AIndex].IsOrganizeImports;
end;

function EditorLspFindOrganizeImports(
  const AList: TEditorLspActionList): Integer;
var
  LI: Integer;
begin
  Result := -1;
  for LI := 0 to AList.Count - 1 do
    if AList.Items[LI].IsOrganizeImports and AList.Items[LI].CanApply then
      Exit(LI);
end;

function LspParseFormatting(const AResultJson, AText: string;
  out AResult: TEditorLspFormatResult): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LItem, LRange, LStart, LEnd: TJsonValue;
  LI: Integer;
  LEdits: TEditorLspTextEditArray;
  LNew: string;
  LStartByte, LOldLen: Int64;
begin
  AResult.Ok := False;
  AResult.Changed := False;
  AResult.NewText := AText;
  AResult.EditCount := 0;
  AResult.Malformed := False;
  Result := False;
  if AResultJson = '' then
  begin
    AResult.Malformed := True;
    Exit;
  end;
  LDoc := JsonParse(AResultJson);
  if LDoc.HasError then
  begin
    AResult.Malformed := True;
    Exit;
  end;
  LRoot := LDoc.Root;
  if LRoot.IsNull then
  begin
    AResult.Ok := True;                { null = 无改动，不是错误 }
    Exit(True);
  end;
  if LRoot.IsObject and LRoot.ObjectHas('result') then
    LRoot := LRoot.ObjectGet('result');
  if not LRoot.IsArray then
  begin
    AResult.Malformed := True;
    Exit;
  end;
  LEdits := nil;
  for LI := 0 to Integer(LRoot.ArrayLen) - 1 do
  begin
    LItem := LRoot.ArrayGet(UInt32(LI));
    if not LItem.IsObject then
      Continue;
    if not LItem.ObjectHas('range') then
      Continue;
    LRange := LItem.ObjectGet('range');
    if not LRange.IsObject then
      Continue;
    if (not LRange.ObjectHas('start')) or (not LRange.ObjectHas('end')) then
      Continue;
    LStart := LRange.ObjectGet('start');
    LEnd := LRange.ObjectGet('end');
    if (not LStart.IsObject) or (not LEnd.IsObject) then
      Continue;
    { UTF-16 (line,character) → 字节：复用 diagnostics 叶的单源换算。
      这里不重复实现——TextPositionToByte 在 lsp.edits 是私有，故走
      EditorDiagnosticByteOfLineText + 逐行定位（见下 helper）。 }
    LStartByte := FormatPositionToByte(AText, LStart);
    LOldLen := FormatPositionToByte(AText, LEnd) - LStartByte;
    if LOldLen < 0 then
      LOldLen := 0;
    if LStartByte < 0 then
      LStartByte := 0;
    if LStartByte > System.Length(AText) then
      LStartByte := System.Length(AText);
    if LStartByte + LOldLen > System.Length(AText) then
      LOldLen := System.Length(AText) - LStartByte;
    SetLength(LEdits, System.Length(LEdits) + 1);
    LEdits[System.Length(LEdits) - 1].StartByte := LStartByte;
    LEdits[System.Length(LEdits) - 1].OldLen := LOldLen;
    if LItem.ObjectHas('newText') then
      LEdits[System.Length(LEdits) - 1].NewText :=
        JsonStr(LItem.ObjectGet('newText'))
    else
      LEdits[System.Length(LEdits) - 1].NewText := '';
  end;
  AResult.EditCount := System.Length(LEdits);
  if AResult.EditCount = 0 then
  begin
    AResult.Ok := True;
    Exit(True);
  end;
  if not EditorLspApplyTextEdits(AText, LEdits, LNew) then
  begin
    AResult.Malformed := True;         { 越界：不改文 }
    Exit;
  end;
  AResult.NewText := LNew;
  AResult.Changed := LNew <> AText;
  AResult.Ok := True;
  Result := True;
end;

end.
