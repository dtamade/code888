unit code888.tui.editor.lsp.edits;

{**
 * editor.lsp.edits — T6.3 L5/L6 共用纯模型：`WorkspaceEdit` / `TextEdit[]` →
 * 可预览、可原子应用的编辑提案（rename / format / codeAction 三处共用）。
 *
 * 职责边界（CONTRACT §94 E 红线）：
 *   · 只做「结构化 JSON → 值类型 + 校验」，零 IO、零线程、零 UI、零 buffer；
 *   · **不写盘**：应用由调用方经既有 buffer 事务（`ReplaceContent`/`Edit`）
 *     逐文件执行；本层只给「按字节、从后往前」的应用序列，保证一次撤销步；
 *   · **不提前造 T7.1 patch 引擎**（§94 E 明确）：这里是最小必要模型——
 *     每文件一个「(起点字节, 删除字节数, 插入文本)」列表；
 *   · 冲突/版本不匹配一律拒绝（返回 False 且 `Conflict` 具名），不做半应用。
 *
 * 协议形状（LSP 3.17 子集）：
 *   WorkspaceEdit =
 *     { changes?: { [uri: string]: TextEdit[] }
 *       , documentChanges?: (TextDocumentEdit | CreateFile | RenameFile
 *                            | DeleteFile)[] }
 *   TextDocumentEdit = { textDocument: { uri, version?: integer|null }
 *                        , edits: TextEdit[] }
 *   TextEdit = { range: Range, newText: string }
 *   （`AnnotatedTextEdit` 的 `annotationId` 忽略不报错。）
 *
 * 版本校验（L5 的 `BaseVersion` 语义）：
 *   调用方给出「当前打开文档的 version 快照」（`ACurrentVersions`，
 *   按 path 查）。`documentChanges` 里 `version=null` 表示「不校验」；
 *   给了整数且与快照不等 → **整单拒绝**（Conflict='version'），
 *   不部分应用——这正是 nvim/VSCode 的 stale rename 保护。
 *
 * 行列换算：LSP 是 0-based line + UTF-16 码元 character。本层用
 *   `EditorDiagnosticByteOfLineText`（诊断层同一单源纯函数）把位置换成
 *   **该文件文本内的字节偏移**；行越界按文本末（与诊断/问题面板同口径）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  { 单次提案的文件数帽（UI 预览不可能列更多；超出整单拒绝而非静默截断）。 }
  kEditorLspEditMaxFiles = 64;
  { 单文件编辑数帽（同理，超出拒绝）。 }
  kEditorLspEditMaxPerFile = 4096;

type
  { 一条待应用的文本改动（**字节口径**，同一文件内已排好序）。 }
  TEditorLspTextEdit = record
    StartByte: Int64;          { 起点（文件绝对字节） }
    OldLen: Int64;             { 要删除的字节数（0 = 纯插入） }
    NewText: string;           { 插入文本 }
  end;
  TEditorLspTextEditArray = array of TEditorLspTextEdit;

  { 一个文件的全部改动。 }
  TEditorLspFileEdit = record
    Uri: string;
    Path: string;              { URI 解码后路径（fail-soft 保留原串） }
    Version: Int64;            { -1 = 未给版本（不校验） }
    Edits: TEditorLspTextEditArray;
    LineDeltas: Integer;       { 净行数变化（预览显示 `+N/-M` 用；供预算） }
    AddedLines, RemovedLines: Integer;
  end;
  TEditorLspFileEditArray = array of TEditorLspFileEdit;

  TEditorLspConflict = (elcNone, elcVersion, elcTooManyFiles, elcTooManyEdits,
    elcEmpty, elcMalformed, elcOverlap);

  { 编辑提案（值类型；只读消费）。 }
  TEditorLspProposal = record
    Files: TEditorLspFileEditArray;
    FileCount: Integer;
    EditCount: Integer;        { 全部文件的 edit 条数合计 }
    Conflict: TEditorLspConflict;
    ConflictPath: string;      { 冲突所在文件（空 = 全局） }
    ConflictDetail: string;    { 具名细节（版本号等），供状态行提示 }
  end;

{ 版本快照查询：返回该路径当前 version；<0 = 未知（不校验）。 }
type
  TEditorLspVersionLookup = function(const APath: string): Int64 of object;
  TEditorLspTextLookup = function(const APath: string): string of object;

{ 解析 `WorkspaceEdit`（rename / codeAction）或裸 `TextEdit[]`（formatting，
  此时 ACurrentUri 指定目标文件）为提案。
  ATextLookup：按 path 取当前全文（**必需**，用于 UTF-16 位置换算字节）；
  未命中（空串）→ 该文件整单拒绝（elcMalformed），绝不猜字节。
  AVersions：按 path 取当前 version，用于 `documentChanges` 的 `version`
  校验（`version=null` 或缺失 = 不校验）。
  返回 False 且 `Conflict <> elcNone`：调用方据此提示并零副作用。 }
function LspParseWorkspaceEdit(const AResultJson, ACurrentUri: string;
  ATextLookup: TEditorLspTextLookup; AVersions: TEditorLspVersionLookup;
  out AProposal: TEditorLspProposal): Boolean;

{ 便捷判定：有可应用编辑。 }
function EditorLspProposalVisible(const AProposal: TEditorLspProposal): Boolean;

{ 提案标题（`N 个文件 / M 处修改` 或冲突文；供状态行/预览框标题）。 }
function EditorLspProposalTitle(const AProposal: TEditorLspProposal): string;

{ 单文件预览行（`path +N -M` 或 `path (k 处)`）。 }
function EditorLspFileEditText(const AFile: TEditorLspFileEdit): string;

{ 把一组 edits 应用到 AText，返回新全文。
  **逆序**应用（叶已按 StartByte 升序排列，故从后往前），保证前一条的
  偏移不被后一条影响。任一 edit 越界（StartByte<0 或 Start+OldLen>长度）
  → 返回 False 且 ANewText 保持**原样**（调用方据此零副作用退出）。
  纯函数：不碰 buffer、不写盘；rename 与 format 共用这一份实现。 }
function EditorLspApplyTextEdits(const AText: string;
  const AEdits: TEditorLspTextEditArray; out ANewText: string): Boolean;

implementation

uses
  code888.tui.editor.diagnostics,       { EditorDiagnosticByteOfLineText 单源 }
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.replace;

function JsonStr(const V: TJsonValue): string;
begin
  if V.IsStr then
    Result := V.AsStr.ToString
  else
    Result := '';
end;

{ LSP uinteger 落在 JSON number（Int64）。Integer(AsInt) 会在 >2^31 时回绕：
  line=2^32→0 / 2^31→负极大→钳 0，编辑提案会把「第 4 亿行」的修改静默
  应用到文件开头（改坏用户数据）。饱和钳到 [0, High(Integer)]，越界大值
  经 TextPositionToByte 落到文末字节；负数/畸形归 0。与 diagnostics /
  lsp.hover / lsp.semantics / lsp.symbols / navstate 各叶同款私有 helper，
  刻意不跨单元引依赖（两叶各自 3 行、可独立门测，见 UriToPath 裁决）。 }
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

function HexVal(ACh: Char): Integer;
begin
  case ACh of
    '0'..'9': Result := Ord(ACh) - Ord('0');
    'a'..'f': Result := Ord(ACh) - Ord('a') + 10;
    'A'..'F': Result := Ord(ACh) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

{ 与 locations 叶同口径的 URI→路径（fail-soft 保留原串）。
  刻意不跨单元复用：两叶各自 10 行，比引入相互依赖更清晰（都可独立门测）。 }
function UriToPath(const AUri: string): string;
var
  LRest: string;
  I, L, LHi, LLo: Integer;
begin
  Result := AUri;
  if AUri = '' then
    Exit;
  if (System.Length(AUri) < 7) or
    (LowerCase(System.Copy(AUri, 1, 7)) <> 'file://') then
    Exit;
  LRest := System.Copy(AUri, 8, MaxInt);
  if (LRest <> '') and (LRest[1] <> '/') then
    Exit;
  Result := '';
  I := 1;
  L := System.Length(LRest);
  while I <= L do
  begin
    if (LRest[I] = '%') and (I + 2 <= L) then
    begin
      LHi := HexVal(LRest[I + 1]);
      LLo := HexVal(LRest[I + 2]);
      if (LHi >= 0) and (LLo >= 0) then
      begin
        Result := Result + AnsiChar(LHi * 16 + LLo);
        Inc(I, 3);
        Continue;
      end;
      Result := AUri;
      Exit;
    end;
    Result := Result + LRest[I];
    Inc(I);
  end;
  if (System.Length(Result) >= 3) and (Result[1] = '/') and
    (Result[3] = ':') then
    Result := System.Copy(Result, 2, MaxInt);
end;

procedure ResetProposal(out AProposal: TEditorLspProposal);
begin
  AProposal := Default(TEditorLspProposal);
  AProposal.Files := nil;
  AProposal.FileCount := 0;
  AProposal.EditCount := 0;
  AProposal.Conflict := elcNone;
  AProposal.ConflictPath := '';
  AProposal.ConflictDetail := '';
end;

{ 纯文本行表：返回第 ARow 行的行文与行首字节（0-based 行）。
  AText 为全文（LF 归一由调用方保证——编辑器内存模型恒 LF）。
  行越界：行文空、行首 = 全文长（与诊断/问题面板同口径）。 }
procedure TextLineAt(const AText: string; ARow: Integer;
  out ALineText: string; out ALineStart: Int64);
var
  I, L, LRow: Integer;
  LStart: Int64;
begin
  ALineText := '';
  ALineStart := System.Length(AText);
  if ARow < 0 then
    Exit;
  LRow := 0;
  LStart := 1;                         { 1-based 游标 }
  L := System.Length(AText);
  I := 1;
  while I <= L + 1 do
  begin
    if (I = L + 1) or (AText[I] = #10) then
    begin
      if LRow = ARow then
      begin
        ALineText := System.Copy(AText, LStart, I - LStart);
        ALineStart := LStart - 1;      { 转 0-based 字节 }
        Exit;
      end;
      Inc(LRow);
      LStart := I + 1;
    end;
    Inc(I);
  end;
end;

{ LSP (line, UTF-16 character) → 全文绝对字节。单源复用诊断层的
  `EditorDiagnosticByteOfLineText`（同一 UTF-16 前缀换算口径）。 }
function TextPositionToByte(const AText: string; ALine, ACharacter: Integer):
  Int64;
var
  LLineText: string;
  LLineStart: Int64;
begin
  TextLineAt(AText, ALine, LLineText, LLineStart);
  Result := EditorDiagnosticByteOfLineText(LLineText, LLineStart, ACharacter);
end;

{ 从 range 起点算字节偏移。AText 是全文（用于行首/行文）。 }
function RangeStartByte(const AText: string; ARange: TJsonValue;
  out AStartByte: Int64): Boolean;
var
  LStart: TJsonValue;
  LLine, LChar: Integer;
  LLen: Int64;
begin
  Result := False;
  AStartByte := 0;
  if not ARange.IsObject or (not ARange.ObjectHas('start')) then
    Exit;
  LStart := ARange.ObjectGet('start');
  if not LStart.IsObject then
    Exit;
  LLine := 0;
  LChar := 0;
  if LStart.ObjectHas('line') then
    LLine := ClampLspCoord(LStart.ObjectGet('line'));
  if LStart.ObjectHas('character') then
    LChar := ClampLspCoord(LStart.ObjectGet('character'));
  if LLine < 0 then
    LLine := 0;
  if LChar < 0 then
    LChar := 0;
  AStartByte := TextPositionToByte(AText, LLine, LChar);
  LLen := System.Length(AText);
  if AStartByte > LLen then
    AStartByte := LLen;
  Result := True;
end;

{ range 终点字节（用于算 OldLen）。 }
function RangeEndByte(const AText: string; ARange: TJsonValue;
  out AEndByte: Int64): Boolean;
var
  LEnd: TJsonValue;
  LLine, LChar: Integer;
  LLen: Int64;
begin
  Result := False;
  AEndByte := 0;
  if not ARange.IsObject or (not ARange.ObjectHas('end')) then
    Exit;
  LEnd := ARange.ObjectGet('end');
  if not LEnd.IsObject then
    Exit;
  LLine := 0;
  LChar := 0;
  if LEnd.ObjectHas('line') then
    LLine := ClampLspCoord(LEnd.ObjectGet('line'));
  if LEnd.ObjectHas('character') then
    LChar := ClampLspCoord(LEnd.ObjectGet('character'));
  if LLine < 0 then
    LLine := 0;
  if LChar < 0 then
    LChar := 0;
  AEndByte := TextPositionToByte(AText, LLine, LChar);
  LLen := System.Length(AText);
  if AEndByte > LLen then
    AEndByte := LLen;
  Result := True;
end;

{ 解析一个 TextEdit 数组到文件编辑；失败返回 False（AConflict 具名）。 }
function ParseEdits(const AEdits: TJsonValue; const AText: string;
  var AFile: TEditorLspFileEdit;      { var：out 会清空已设的 Uri/Path/Version }
  out AConflict: TEditorLspConflict; out ADetail: string): Boolean;
var
  LI, LN, LOut: Integer;
  LItem, LRange: TJsonValue;
  LStart, LEnd: Int64;
  LEdit: TEditorLspTextEdit;
begin
  Result := False;
  AConflict := elcNone;
  ADetail := '';
  { 只复位本函数拥有的字段；Uri/Path/Version 由调用方设，必须保留。 }
  AFile.Edits := nil;
  AFile.LineDeltas := 0;
  AFile.AddedLines := 0;
  AFile.RemovedLines := 0;
  if not AEdits.IsArray then
  begin
    AConflict := elcMalformed;
    ADetail := 'edits not array';
    Exit;
  end;
  LN := Integer(AEdits.ArrayLen);
  if LN = 0 then
  begin
    AConflict := elcEmpty;
    ADetail := 'empty edits';
    Exit;
  end;
  if LN > kEditorLspEditMaxPerFile then
  begin
    AConflict := elcTooManyEdits;
    ADetail := IntToStr(LN);
    Exit;
  end;

  System.SetLength(AFile.Edits, LN);
  LOut := 0;
  for LI := 0 to LN - 1 do
  begin
    LItem := AEdits.ArrayGet(UInt32(LI));
    if not LItem.IsObject or (not LItem.ObjectHas('range')) then
    begin
      AConflict := elcMalformed;
      ADetail := 'edit missing range';
      Exit;
    end;
    LRange := LItem.ObjectGet('range');
    if not RangeStartByte(AText, LRange, LStart) then
    begin
      AConflict := elcMalformed;
      ADetail := 'bad range start';
      Exit;
    end;
    if not RangeEndByte(AText, LRange, LEnd) then
    begin
      AConflict := elcMalformed;
      ADetail := 'bad range end';
      Exit;
    end;
    if LEnd < LStart then
      LEnd := LStart;
    LEdit.StartByte := LStart;
    LEdit.OldLen := LEnd - LStart;
    LEdit.NewText := JsonStr(LItem.ObjectGet('newText'));

    { LSP 不保证 edits 有序：这里只收集，排序与重叠检测统一在
      SortAndValidate（排序后判断才可靠）。 }
    AFile.Edits[LOut] := LEdit;
    Inc(LOut);
  end;
  System.SetLength(AFile.Edits, LOut);
  Result := True;
end;

{ 排序 + 重叠检查：按 StartByte 升序；相邻两条若前一条的 [start, start+oldlen)
  与后一条起点相交（且后一条不是纯插入于同一位置）→ elcOverlap。 }
function SortAndValidate(var AFile: TEditorLspFileEdit;
  out ADetail: string): Boolean;
var
  I, J: Integer;
  LKey: TEditorLspTextEdit;
  LPrevEnd: Int64;
  LDelta, LInserted: Integer;
begin
  Result := False;
  ADetail := '';
  for I := 1 to System.High(AFile.Edits) do
  begin
    LKey := AFile.Edits[I];
    J := I - 1;
    while (J >= 0) and (AFile.Edits[J].StartByte > LKey.StartByte) do
    begin
      AFile.Edits[J + 1] := AFile.Edits[J];
      Dec(J);
    end;
    AFile.Edits[J + 1] := LKey;
  end;

  LPrevEnd := -1;
  for I := 0 to System.High(AFile.Edits) do
  begin
    if (LPrevEnd >= 0) and (AFile.Edits[I].StartByte < LPrevEnd) then
    begin
      ADetail := 'overlap at byte ' + IntToStr(AFile.Edits[I].StartByte);
      Exit;
    end;
    LPrevEnd := AFile.Edits[I].StartByte + AFile.Edits[I].OldLen;
  end;

  { 行数统计（预览 `+N/-M`）：按「删除文本内换行数」与「插入文本内换行数」
    计；边界行是否合并需全文上下文，此处只给预算量级（不虚报精确值）。 }
  LDelta := 0;
  for I := 0 to System.High(AFile.Edits) do
  begin
    LInserted := 0;
    for J := 1 to System.Length(AFile.Edits[I].NewText) do
      if AFile.Edits[I].NewText[J] = #10 then
        Inc(LInserted);
    Inc(AFile.AddedLines, LInserted);
    Inc(LDelta, LInserted);
  end;
  AFile.LineDeltas := LDelta;
  Result := True;
end;

function LspParseWorkspaceEdit(const AResultJson, ACurrentUri: string;
  ATextLookup: TEditorLspTextLookup; AVersions: TEditorLspVersionLookup;
  out AProposal: TEditorLspProposal): Boolean;
var
  LDoc: IJsonDocument;
  LRoot, LChanges, LDocs, LDocEdit, LTextDoc, LEdits: TJsonValue;
  LI, LN, LOut: Integer;
  LUri, LPath: string;
  LText: string;
  LVer: Int64;
  LFile: TEditorLspFileEdit;
  LConflict: TEditorLspConflict;
  LDetail: string;
  LTotalEdits: Integer;
  LDupIdx: Integer;

  function AddFile(const AUri, APath, AText: string; AVersion: Int64;
    AEditsJson: TJsonValue): Boolean;
  begin
    Result := False;
    if AProposal.FileCount >= kEditorLspEditMaxFiles then
    begin
      AProposal.Conflict := elcTooManyFiles;
      AProposal.ConflictDetail := IntToStr(AProposal.FileCount + 1);
      Exit;
    end;
    LFile := Default(TEditorLspFileEdit);
    LFile.Uri := AUri;
    LFile.Path := APath;
    LFile.Version := AVersion;
    if not ParseEdits(AEditsJson, AText, LFile, LConflict, LDetail) then
    begin
      AProposal.Conflict := LConflict;
      AProposal.ConflictPath := APath;
      AProposal.ConflictDetail := LDetail;
      Exit;
    end;
    if not SortAndValidate(LFile, LDetail) then
    begin
      AProposal.Conflict := elcOverlap;
      AProposal.ConflictPath := APath;
      AProposal.ConflictDetail := LDetail;
      Exit;
    end;
    { 同一 path 出现两次（changes + documentChanges 并存会触发）：拒绝而非
      覆盖，避免静默丢编辑。 }
    LDupIdx := 0;
    while LDupIdx < AProposal.FileCount do
    begin
      if AProposal.Files[LDupIdx].Path = APath then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictPath := APath;
        AProposal.ConflictDetail := 'duplicate document entry';
        Exit;
      end;
      Inc(LDupIdx);
    end;
    System.SetLength(AProposal.Files, AProposal.FileCount + 1);
    AProposal.Files[AProposal.FileCount] := LFile;
    Inc(AProposal.FileCount);
    LTotalEdits := LTotalEdits + System.Length(LFile.Edits);
    Result := True;
  end;

begin
  ResetProposal(AProposal);
  LTotalEdits := 0;
  Result := False;
  if AResultJson = '' then
  begin
    AProposal.Conflict := elcEmpty;
    Exit;
  end;
  LDoc := JsonParse(AResultJson);
  { formatting 的 result 是**裸 TextEdit[]**（数组根）；WorkspaceEdit 是对象根。
    两者都合法，其余（标量/null）拒绝。 }
  if LDoc.HasError or
    ((not LDoc.Root.IsObject) and (not LDoc.Root.IsArray)) then
  begin
    AProposal.Conflict := elcMalformed;
    AProposal.ConflictDetail := 'not object/array';
    Exit;
  end;
  LRoot := LDoc.Root;
  if LRoot.ObjectHas('error') then
  begin
    AProposal.Conflict := elcMalformed;
    AProposal.ConflictDetail := 'error payload';
    Exit;
  end;

  { 裸 TextEdit[]（formatting 的 result）：目标 = ACurrentUri。 }
  if LRoot.IsArray then
  begin
    if ACurrentUri = '' then
    begin
      AProposal.Conflict := elcMalformed;
      AProposal.ConflictDetail := 'text edits without target uri';
      Exit;
    end;
    LPath := UriToPath(ACurrentUri);
    LText := '';
    if Assigned(ATextLookup) then
      LText := ATextLookup(LPath);
    if LText = '' then
    begin
      AProposal.Conflict := elcMalformed;
      AProposal.ConflictPath := LPath;
      AProposal.ConflictDetail := 'no current text';
      Exit;
    end;
    if not AddFile(ACurrentUri, LPath, LText, -1, LRoot) then
      Exit;
    AProposal.EditCount := LTotalEdits;
    Result := AProposal.EditCount > 0;
    if not Result then
      AProposal.Conflict := elcEmpty;
    Exit;
  end;

  { `{"result": …}` 包裹（agent 风格）或直接 WorkspaceEdit。 }
  if LRoot.ObjectHas('result') and LRoot.ObjectGet('result').IsObject then
    LRoot := LRoot.ObjectGet('result');

  { 1) documentChanges（优先：带 version，可校验） }
  if LRoot.ObjectHas('documentChanges') then
  begin
    LDocs := LRoot.ObjectGet('documentChanges');
    if not LDocs.IsArray then
    begin
      AProposal.Conflict := elcMalformed;
      AProposal.ConflictDetail := 'documentChanges not array';
      Exit;
    end;
    LN := Integer(LDocs.ArrayLen);
    for LI := 0 to LN - 1 do
    begin
      LDocEdit := LDocs.ArrayGet(UInt32(LI));
      if not LDocEdit.IsObject then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictDetail := 'documentChanges entry not object';
        Exit;
      end;
      { 资源操作（create/rename/delete）不在本卡（§94 E：不造文件系统事务）。 }
      if LDocEdit.ObjectHas('kind') then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictPath := JsonStr(LDocEdit.ObjectGet('kind'));
        AProposal.ConflictDetail := 'resource operation unsupported';
        Exit;
      end;
      if not LDocEdit.ObjectHas('textDocument') then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictDetail := 'entry missing textDocument';
        Exit;
      end;
      LTextDoc := LDocEdit.ObjectGet('textDocument');
      if not LTextDoc.IsObject then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictDetail := 'textDocument not object';
        Exit;
      end;
      LUri := JsonStr(LTextDoc.ObjectGet('uri'));
      if LUri = '' then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictDetail := 'missing uri';
        Exit;
      end;
      LPath := UriToPath(LUri);

      LVer := -1;                        { 缺省 = 不校验 }
      if LTextDoc.ObjectHas('version') then
      begin
        if LTextDoc.ObjectGet('version').IsInt then
          LVer := LTextDoc.ObjectGet('version').AsInt;
        { version=null → LVer 保持 -1（不校验） }
      end;

      LText := '';
      if Assigned(ATextLookup) then
        LText := ATextLookup(LPath);
      if LText = '' then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictPath := LPath;
        AProposal.ConflictDetail := 'no current text';
        Exit;
      end;

      if (LVer >= 0) and Assigned(AVersions) then
      begin
        LDupIdx := 0;
        if AVersions(LPath) <> LVer then
        begin
          AProposal.Conflict := elcVersion;
          AProposal.ConflictPath := LPath;
          AProposal.ConflictDetail := 'base ' + IntToStr(LVer) + ' vs current ' +
            IntToStr(AVersions(LPath));
          Exit;
        end;
      end;

      if not LDocEdit.ObjectHas('edits') then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictPath := LPath;
        AProposal.ConflictDetail := 'entry missing edits';
        Exit;
      end;
      LEdits := LDocEdit.ObjectGet('edits');
      if not AddFile(LUri, LPath, LText, LVer, LEdits) then
        Exit;
    end;
    AProposal.EditCount := LTotalEdits;
    Result := AProposal.EditCount > 0;
    if not Result then
      AProposal.Conflict := elcEmpty;
    Exit;
  end;

  { 2) changes（无 version，不可校验——如实按「不校验」处理） }
  if LRoot.ObjectHas('changes') then
  begin
    LChanges := LRoot.ObjectGet('changes');
    if not LChanges.IsObject then
    begin
      AProposal.Conflict := elcMalformed;
      AProposal.ConflictDetail := 'changes not object';
      Exit;
    end;
    LN := Integer(LChanges.ObjectLen);
    for LI := 0 to LN - 1 do
    begin
      if AProposal.FileCount >= kEditorLspEditMaxFiles then
      begin
        AProposal.Conflict := elcTooManyFiles;
        AProposal.ConflictDetail := IntToStr(AProposal.FileCount + 1);
        Exit;
      end;
      LUri := LChanges.ObjectKeyAt(UInt32(LI)).ToString;
      LPath := UriToPath(LUri);
      LText := '';
      if Assigned(ATextLookup) then
        LText := ATextLookup(LPath);
      if LText = '' then
      begin
        AProposal.Conflict := elcMalformed;
        AProposal.ConflictPath := LPath;
        AProposal.ConflictDetail := 'no current text';
        Exit;
      end;
      if not AddFile(LUri, LPath, LText, -1,
        LChanges.ObjectValueAt(UInt32(LI))) then
        Exit;
    end;
    AProposal.EditCount := LTotalEdits;
    Result := AProposal.EditCount > 0;
    if not Result then
      AProposal.Conflict := elcEmpty;
    Exit;
  end;

  AProposal.Conflict := elcMalformed;
  AProposal.ConflictDetail := 'no changes/documentChanges';
end;

function EditorLspProposalVisible(const AProposal: TEditorLspProposal): Boolean;
begin
  Result := (AProposal.Conflict = elcNone) and (AProposal.EditCount > 0);
end;

function EditorLspProposalTitle(const AProposal: TEditorLspProposal): string;
begin
  case AProposal.Conflict of
    elcNone:
      Result := IntToStr(AProposal.FileCount) + ' 个文件 / ' +
        IntToStr(AProposal.EditCount) + ' 处修改';
    elcVersion:
      Result := '版本冲突（文档已变更，请重试）';
    elcTooManyFiles:
      Result := '文件过多（> ' + IntToStr(kEditorLspEditMaxFiles) + '）';
    elcTooManyEdits:
      Result := '单文件修改过多（> ' + IntToStr(kEditorLspEditMaxPerFile) + '）';
    elcEmpty:
      Result := '无修改';
    elcOverlap:
      Result := '修改区间重叠';
  else
    Result := '无法解析编辑';
  end;
  if (AProposal.Conflict <> elcNone) and (AProposal.ConflictDetail <> '') then
    Result := Result + '：' + AProposal.ConflictDetail;
end;

function EditorLspFileEditText(const AFile: TEditorLspFileEdit): string;
var
  LBase: string;
begin
  LBase := ExtractFileName(AFile.Path);
  if LBase = '' then
    LBase := AFile.Path;
  Result := LBase + ' (' + IntToStr(System.Length(AFile.Edits)) + ' 处)';
end;

function EditorLspApplyTextEdits(const AText: string;
  const AEdits: TEditorLspTextEditArray; out ANewText: string): Boolean;
var
  LI, LCount: Integer;
  LWork: string;
begin
  ANewText := AText;
  LCount := System.Length(AEdits);
  if LCount = 0 then
    Exit(True);
  LWork := AText;
  LI := LCount - 1;
  while LI >= 0 do
  begin
    if (AEdits[LI].StartByte < 0) or
      (AEdits[LI].StartByte + AEdits[LI].OldLen > System.Length(LWork)) then
      Exit(False);                     { 越界：ANewText 仍是原串 }
    LWork := System.Copy(LWork, 1, AEdits[LI].StartByte) +
      AEdits[LI].NewText +
      System.Copy(LWork, AEdits[LI].StartByte + AEdits[LI].OldLen + 1, MaxInt);
    Dec(LI);
  end;
  ANewText := LWork;
  Result := True;
end;

end.