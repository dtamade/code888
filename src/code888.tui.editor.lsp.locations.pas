unit code888.tui.editor.lsp.locations;

{**
 * editor.lsp.locations — T6.3 L4 纯解析叶：definition / references 响应 →
 * 可跳转目标列表（供 `NavGoTo` + jumplist 复用）。
 *
 * 复用裁决（CONTRACT §94 E，不造第二套）：
 *   · **JSON 走查与 Location/LocationLink 形状**已由
 *     `code888.tools.lsp.codec.LspParseLocations` 单源实现（支持 `Location`、
 *     `LocationLink{targetUri,targetRange}`、嵌套数组、`{"result":…}` 包裹、
 *     空 `null`），本层**不重复解析 JSON**；
 *   · 本层只补 tui 侧必需的三件事：
 *     1. codec 输出是 **1-based 行**（`LspRangePos` 口径），LSP 协议是
 *        0-based——统一转 0-based，避免调用方各减一次；
 *     2. URI → 文件路径（`file:///a%20b/c.pas` → `/a b/c.pas`），供
 *        `efFileOpen`/比较当前文档；非 file scheme 或解码失败 fail-soft 保留
 *        原串（仍可比对，不丢目标）；
 *     3. 分组与去重：同 URI 同 (line,char) 只保留一条；同文件组在前
 *        （跳转优先留在当前文件），组内按位置升序稳定排序。
 *
 * 不持有、不跳转、不改 buffer：本单元是纯函数叶，零 IO/线程/状态。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tools.lsp.codec;

const
  { 目标数帽：references 在大仓可达数千，列表/菜单不可能全画；超出置
    `Truncated` 由调用方如实提示（不静默丢）。与 codec `kLspMaxItems` 同域，
    这里再收一道到「UI 可呈现」量级。 }
  kEditorLspLocationsMax = 256;

type
  { 一个可跳转目标。Line/Character 恒 **0-based**（LSP 原生口径），
    `Path` 由 URI 解码而来（解码失败时等于 URI 原串）。}
  TEditorLspLocation = record
    Uri: string;
    Path: string;
    Line: Integer;
    Character: Integer;
    InCurrentFile: Boolean;      { UTF-8 路径与当前文档相同时置位 }
  end;
  TEditorLspLocationArray = array of TEditorLspLocation;

  { 解析结果（值类型）。 }
  TEditorLspLocationSet = record
    Items: TEditorLspLocationArray;
    Count: Integer;
    CurrentFileCount: Integer;   { Items 前 CurrentFileCount 条属当前文件 }
    Truncated: Boolean;          { 命中 256 帽 }
  end;

{ 解析 definition / references 的成功 result JSON。
  ACurrentPath = 当前打开文档的 UTF-8 路径（空 = 不区分同文件）。
  返回 False（出参清空）：空串 / 坏 JSON / 顶层 error / 无任何目标。
  True：Items 已去重、当前文件组在前、组内位置升序。 }
function LspParseLocationsForJump(const AResultJson, ACurrentPath: string;
  out ASet: TEditorLspLocationSet): Boolean;

{ 便捷判定：有可跳转目标。 }
function EditorLspLocationsVisible(const ASet: TEditorLspLocationSet): Boolean;

{ 首个目标（无则空记录）——definition 单目标场景的便捷取值。 }
function EditorLspFirstLocation(const ASet: TEditorLspLocationSet):
  TEditorLspLocation;

{ 单行显示文（`basename:line:col`，行列为 **1-based** 展示）。
  同文件省略文件名，只给 `line:col`（与问题面板同口径）。 }
function EditorLspLocationText(const ALoc: TEditorLspLocation;
  ACurrentPath: string): string;

implementation

uses
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.replace;

{ ── URI → 路径 ── }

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

{ file:// URI → 本地路径：去 `file://`（含空 host 的 `file:///`），
  `%XX` 解码；Windows 盘符形 `/C:/x` 去前导斜杠。
  非 file scheme / 畸形转义 → 返回原串（fail-soft，不丢可比对性）。 }
function LocationUriToPath(const AUri: string): string;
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
  { `file://host/path`：host 非空时保留（罕见，按相对路径处理更危险）。 }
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
      { 畸形转义：整串退化（不产出半解码结果）。 }
      Result := AUri;
      Exit;
    end;
    Result := Result + LRest[I];
    Inc(I);
  end;

  { 盘符形 `/C:/x` → `C:/x` }
  if (System.Length(Result) >= 3) and (Result[1] = '/') and
    (Result[3] = ':') then
    Result := System.Copy(Result, 2, MaxInt);
end;

{ 路径比较用归一：反斜杠统一为 '/' 后比较。大小写语义按平台：
  Windows 文件系统大小写不敏感；POSIX 大小写敏感（`/A.pas` 与 `/a.pas`
  是两个文件，无条件 LowerCase 会把它们误判同文件、进而把真跳转目标
  去重丢掉）。斜杠归一与 core `PathStripPrefix` 的「双端 ToSlash 后比较」
  同口径；此处不引 PathNormalize，避免改变 `..` 段语义。 }
function SamePath(const A, B: string): Boolean;
begin
  if (A = '') or (B = '') then
    Exit(False);
  Result := ReplaceSinglePattern(A, '\', '/') =
    ReplaceSinglePattern(B, '\', '/');
  {$IFDEF MSWINDOWS}
  if not Result then
    Result := LowerCase(ReplaceSinglePattern(A, '\', '/')) =
      LowerCase(ReplaceSinglePattern(B, '\', '/'));
  {$ENDIF}
end;

procedure ResetSet(out ASet: TEditorLspLocationSet);
begin
  ASet := Default(TEditorLspLocationSet);
  ASet.Items := nil;
  ASet.Count := 0;
  ASet.CurrentFileCount := 0;
  ASet.Truncated := False;
end;

{ 插入排序（目标通常 < 数十条；O(n^2) 常数量级极小，避免引 TList 依赖）。
  仅对区间 [AFrom, ATo] 按 (Line, Character, Path) 升序。 }
procedure SortRange(var AItems: TEditorLspLocationArray; AFrom, ATo: Integer);
var
  I, J: Integer;
  LKey: TEditorLspLocation;
begin
  for I := AFrom + 1 to ATo do
  begin
    LKey := AItems[I];
    J := I - 1;
    while (J >= AFrom) and
      ((AItems[J].Line > LKey.Line) or
       ((AItems[J].Line = LKey.Line) and
        ((AItems[J].Character > LKey.Character) or
         ((AItems[J].Character = LKey.Character) and
          (AItems[J].Path > LKey.Path))))) do
    begin
      AItems[J + 1] := AItems[J];
      Dec(J);
    end;
    AItems[J + 1] := LKey;
  end;
end;

function LspParseLocationsForJump(const AResultJson, ACurrentPath: string;
  out ASet: TEditorLspLocationSet): Boolean;
var
  LLocs: TLspLocationArray;
  LI, LN, LCur, LOther, LTotal: Integer;
  LLoc: TEditorLspLocation;
  LCurItems, LOtherItems: TEditorLspLocationArray;
  LDup: Boolean;
  LJ: Integer;
begin
  ResetSet(ASet);
  Result := False;
  if AResultJson = '' then
    Exit;
  { 顶层 error 形（bridge ErrorPayload）不当成功目标解析：codec 按
    result/数组走查，error 对象里没有 uri，自然得到 0 条 → False。
    无需在此另做一次字符串探测（旧版留过一个空 if 块，已删）。 }
  if not LspParseLocations(AResultJson, LLocs) then
    Exit;
  LN := System.Length(LLocs);
  if LN = 0 then
    Exit;

  LCurItems := nil;
  LOtherItems := nil;
  LCur := 0;
  LOther := 0;
  LTotal := 0;
  for LI := 0 to LN - 1 do
  begin
    if LTotal >= kEditorLspLocationsMax then
    begin
      ASet.Truncated := True;
      Break;
    end;
    LLoc := Default(TEditorLspLocation);
    LLoc.Uri := LLocs[LI].Uri;
    LLoc.Path := LocationUriToPath(LLocs[LI].Uri);
    { codec 是 1-based（LspRangePos 口径）；LSP 协议 0-based。 }
    LLoc.Line := LLocs[LI].Line - 1;
    LLoc.Character := LLocs[LI].Character - 1;
    if LLoc.Line < 0 then
      LLoc.Line := 0;
    if LLoc.Character < 0 then
      LLoc.Character := 0;
    LLoc.InCurrentFile := SamePath(LLoc.Path, ACurrentPath);

    { 去重：同文件内比 Path+Line+Character（跨文件的相同行列不应合并）。 }
    LDup := False;
    if LLoc.InCurrentFile then
    begin
      for LJ := 0 to LCur - 1 do
        if (LCurItems[LJ].Line = LLoc.Line) and
          (LCurItems[LJ].Character = LLoc.Character) then
        begin
          LDup := True;
          Break;
        end;
    end
    else
    begin
      for LJ := 0 to LOther - 1 do
        if (LOtherItems[LJ].Path = LLoc.Path) and
          (LOtherItems[LJ].Line = LLoc.Line) and
          (LOtherItems[LJ].Character = LLoc.Character) then
        begin
          LDup := True;
          Break;
        end;
    end;
    if LDup then
      Continue;

    if LLoc.InCurrentFile then
    begin
      System.SetLength(LCurItems, LCur + 1);
      LCurItems[LCur] := LLoc;
      Inc(LCur);
    end
    else
    begin
      System.SetLength(LOtherItems, LOther + 1);
      LOtherItems[LOther] := LLoc;
      Inc(LOther);
    end;
    Inc(LTotal);
  end;

  if LTotal = 0 then
    Exit;

  { 组内升序（跳转顺序可预期：从上到下）。 }
  if LCur > 1 then
    SortRange(LCurItems, 0, LCur - 1);
  if LOther > 1 then
    SortRange(LOtherItems, 0, LOther - 1);

  { 当前文件组在前。 }
  LN := LCur + LOther;
  System.SetLength(ASet.Items, LN);
  for LI := 0 to LCur - 1 do
    ASet.Items[LI] := LCurItems[LI];
  for LI := 0 to LOther - 1 do
    ASet.Items[LCur + LI] := LOtherItems[LI];
  ASet.Count := LN;
  ASet.CurrentFileCount := LCur;
  Result := True;
end;

function EditorLspLocationsVisible(const ASet: TEditorLspLocationSet): Boolean;
begin
  Result := ASet.Count > 0;
end;

function EditorLspFirstLocation(const ASet: TEditorLspLocationSet):
  TEditorLspLocation;
begin
  Result := Default(TEditorLspLocation);
  if (ASet.Count > 0) and (System.Length(ASet.Items) > 0) then
    Result := ASet.Items[0];
end;

function EditorLspLocationText(const ALoc: TEditorLspLocation;
  ACurrentPath: string): string;
var
  LBase: string;
begin
  if SamePath(ALoc.Path, ACurrentPath) then
    Result := IntToStr(ALoc.Line + 1) + ':' + IntToStr(ALoc.Character + 1)
  else
  begin
    LBase := ExtractFileName(ALoc.Path);
    if LBase = '' then
      LBase := ALoc.Path;
    Result := LBase + ':' + IntToStr(ALoc.Line + 1) + ':' +
      IntToStr(ALoc.Character + 1);
  end;
end;

end.
