unit code888.tui.editor.problems;

{**
 * editor.problems — 编辑器问题面板纯模型（T6.2 L3，layer 4）。
 *
 * 只做「诊断存储 → 可导航问题列表」的投影：
 *   · 从 `TEditorDiagnosticStore` 快照出扁平问题数组（severity 过滤）；
 *   · 稳定排序（URI → 行字节序 → severity 排名 → message），供面板与
 *     F8/Shift+F8 循环导航；
 *   · 光标位置 → 下一个/上一个问题下标（环绕），面板开面初始选中；
 *   · file:// URI → 本地路径（RFC 8089 空 host/localhost + percent decode）；
 *   · 面板行文/标题/空态文案（纯函数，渲染层只截断显示宽）。
 *
 * 不渲染、不持 TUI 状态、不碰 store 内部：store 只借用；过滤/选择/开合
 * 状态归页面控制器，渲染归 `code888.tui.session.view.problems`。快照只在
 * 显式 `Invalidate` 后重建，面板关闭/F8 未使用时零重建开销。
 *
 * 复用（全局规则 §8）：
 *   · 排序 = core `collections.algorithms.Sort<T>`，不造第二套排序器；
 *   · percent decode = core `encoding.url.PercentDecode`（fail-soft，'+' 保
 *     字面）；路径基名 = core `path.ExtractFileName`；
 *   · 诊断/severity 语义 = `code888.tui.editor.diagnostics` 单源。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.tui.editor.diagnostics;

type
  { 面板 severity 过滤位图（空集 = 显示 0 条，不是全显）。 }
  TEditorProblemSeverities = set of TEditorDiagnosticSeverity;

const
  EditorProblemAllSeverities: TEditorProblemSeverities =
    [edsError, edsWarning, edsInformation, edsHint];

type
  { 一条可导航问题（诊断快照；字符串与 store 共享引用）。Path 在重建时
    按 URI 只解码一次，渲染/跳转 O(1)。 }
  TEditorProblem = record
    Uri: string;
    Path: string;
    Severity: TEditorDiagnosticSeverity;
    Line, Character: Integer;    { LSP 0-based }
    StartByte, EndByte: Int64;
    Message: string;
    Source: string;
    Code: string;
  end;
  TEditorProblemArray = array of TEditorProblem;

  { 问题列表（借用 store，不拥有）。所有读取入口先按需重建。 }
  TEditorProblems = class
  private
    FStore: TEditorDiagnosticStore;
    FItems: TEditorProblemArray;
    FMask: TEditorProblemSeverities;
    FDirty: Boolean;
    FTotal: Integer;
    function PositionIndex(const AUri: string; AByte: Int64): Integer;
  public
    constructor Create(AStore: TEditorDiagnosticStore);
    { 过滤集合变更：标脏，下次读取生效。相同集合不重复标脏。 }
    procedure SetFilter(AMask: TEditorProblemSeverities);
    function Filter: TEditorProblemSeverities;
    { 翻转一个 severity；返回翻转后是否可见。 }
    function ToggleSeverity(ASeverity: TEditorDiagnosticSeverity): Boolean;
    { store 发布/清除后由调用方标脏（本类不监听 store）。 }
    procedure Invalidate;
    { 标脏时才重建；未标脏 O(1)。 }
    procedure Rebuild;
    { 过滤后条数（重建后 O(1)）。 }
    function Count: Integer;
    { 过滤前 store 条数（标题的 X/Y 用）。 }
    function TotalCount: Integer;
    function Get(AIndex: Integer): TEditorProblem;
    { 快照数组（调用方只读；已按稳定顺序排序）。 }
    function Items: TEditorProblemArray;
    { 排序序中第一个 (Uri, StartByte) >= 给定位置的全局下标；无 → Count。
      当前文件无问题时自然落到后续文件的第一条。 }
    function PositionOf(const AUri: string; AByte: Int64): Integer;
    { 从位置前进/后退一个（+1/-1；0 = 当前位置），环绕；空列表 → -1。 }
    function StepFrom(const AUri: string; AByte: Int64;
      ADelta: Integer): Integer;
    { 面板开面初始选中：当前位置或之后的第一条；越过末尾回 0。 }
    function InitialIndex(const AUri: string; AByte: Int64): Integer;
  end;

{ file:// URI → 本地路径：空 host / localhost；percent decode；Windows
  `/C:/x` 去前导斜杠。非 file://、远端 host、空路径 → ''（fail-soft）。 }
function EditorProblemUriToPath(const AUri: string): string;

{ 1-based `行:列`（显示用；LSP 输入为 0-based）。 }
function EditorProblemLineCol(const P: TEditorProblem): string;

{ 面板行文：`[文件名:]行:列  message  [source code]`。
  ACurrentUri = 当前打开文档 URI（同文件省略文件名前缀）；异文件用路径
  基名（面板一行放不下全路径，完整路径仍在 P.Path 供跳转）。 }
function EditorProblemRowText(const P: TEditorProblem;
  const ACurrentUri: string): string;

{ 面板标题：` 问题 · 过滤数[／总数]条[ · 可见 severity 字母]`。过滤全开
  时不带尾部。 }
function EditorProblemTitle(ACount, ATotal: Integer;
  AMask: TEditorProblemSeverities): string;

{ 面板空态：有诊断但被过滤光 → 提示调整筛选；否则诚实 `无诊断`。 }
function EditorProblemEmptyText(AHasAnyDiagnostic: Boolean): string;

implementation

uses
  nextpas.core.collections.algorithms,
  nextpas.core.encoding.url,
  nextpas.core.path,
  nextpas.core.text.compare,
  nextpas.core.text.conv;

function CompareProblem(const A, B: TEditorProblem; AData: Pointer): SizeInt;
var
  LC: Integer;
begin
  LC := TextCompare(A.Uri, B.Uri);
  if LC <> 0 then
    Exit(LC);
  if A.StartByte < B.StartByte then
    Exit(-1);
  if A.StartByte > B.StartByte then
    Exit(1);
  if A.EndByte < B.EndByte then
    Exit(-1);
  if A.EndByte > B.EndByte then
    Exit(1);
  LC := EditorDiagnosticSeverityRank(A.Severity) -
    EditorDiagnosticSeverityRank(B.Severity);
  if LC <> 0 then
    Exit(LC);
  Result := TextCompare(A.Message, B.Message);
end;

constructor TEditorProblems.Create(AStore: TEditorDiagnosticStore);
begin
  inherited Create;
  FStore := AStore;
  FItems := nil;
  FMask := EditorProblemAllSeverities;
  FDirty := True;
  FTotal := 0;
end;

procedure TEditorProblems.SetFilter(AMask: TEditorProblemSeverities);
begin
  if AMask = FMask then
    Exit;
  FMask := AMask;
  FDirty := True;
end;

function TEditorProblems.Filter: TEditorProblemSeverities;
begin
  Result := FMask;
end;

function TEditorProblems.ToggleSeverity(
  ASeverity: TEditorDiagnosticSeverity): Boolean;
begin
  if ASeverity in FMask then
    Exclude(FMask, ASeverity)
  else
    Include(FMask, ASeverity);
  FDirty := True;
  Result := ASeverity in FMask;
end;

procedure TEditorProblems.Invalidate;
begin
  FDirty := True;
end;

procedure TEditorProblems.Rebuild;
var
  LG, LI, LN, LCount, LFiles: Integer;
  LD: TEditorDiagnostic;
  LPath: string;
  LSorted: Boolean;
begin
  if not FDirty then
    Exit;
  FDirty := False;
  FItems := nil;
  FTotal := 0;
  if FStore = nil then
    Exit;
  LFiles := FStore.FileCount;
  if LFiles <= 0 then
    Exit;
  LN := FStore.Count;
  if LN <= 0 then
    Exit;
  System.SetLength(FItems, LN);
  LCount := 0;
  LSorted := True;
  { 按组遍历（FileCount/FileDiagnosticCount/FileDiagnostic 均 O(1)）：
    不用扁平 `Get(i)` 逐条取，避免 n 条 × O(n) 定位的 O(n²) 重建。 }
  for LG := 0 to LFiles - 1 do
    for LI := 0 to FStore.FileDiagnosticCount(LG) - 1 do
    begin
      LD := FStore.FileDiagnostic(LG, LI);
      Inc(FTotal);
      if not (LD.Severity in FMask) then
        Continue;
      FItems[LCount].Uri := LD.Uri;
      FItems[LCount].Path := '';
      FItems[LCount].Severity := LD.Severity;
      FItems[LCount].Line := LD.StartLine;
      FItems[LCount].Character := LD.StartCharacter;
      FItems[LCount].StartByte := LD.StartByte;
      FItems[LCount].EndByte := LD.EndByte;
      FItems[LCount].Message := LD.Message;
      FItems[LCount].Source := LD.Source;
      FItems[LCount].Code := LD.Code;
      if (LCount > 0) and
        (CompareProblem(FItems[LCount], FItems[LCount - 1], nil) < 0) then
        LSorted := False;
      Inc(LCount);
    end;
  if LCount <= 0 then
  begin
    FItems := nil;
    Exit;
  end;
  System.SetLength(FItems, LCount);
  { 常见路径：LSP 按行发布，组序已有序 → 跳过一次 4096 条记录排序（面板
    开面从 ~5ms 降到 ~1ms）；乱序发布（测试/服务端重排）仍走单源 Sort。 }
  if not LSorted then
    specialize Sort<TEditorProblem>(FItems, @CompareProblem, nil);
  { 排序后同 URI 相邻：每个 URI 只 percent-decode 一次。 }
  LPath := '';
  for LI := 0 to LCount - 1 do
  begin
    if (LI = 0) or (FItems[LI].Uri <> FItems[LI - 1].Uri) then
      LPath := EditorProblemUriToPath(FItems[LI].Uri);
    FItems[LI].Path := LPath;
  end;
end;

function TEditorProblems.Count: Integer;
begin
  Rebuild;
  Result := System.Length(FItems);
end;

function TEditorProblems.TotalCount: Integer;
begin
  Rebuild;
  Result := FTotal;
end;

function TEditorProblems.Get(AIndex: Integer): TEditorProblem;
begin
  Rebuild;
  if (AIndex < 0) or (AIndex >= System.Length(FItems)) then
    Exit(Default(TEditorProblem));
  Result := FItems[AIndex];
end;

function TEditorProblems.Items: TEditorProblemArray;
begin
  Rebuild;
  Result := FItems;
end;

function TEditorProblems.PositionIndex(const AUri: string; AByte: Int64): Integer;
var
  LI, LC: Integer;
begin
  Rebuild;
  for LI := 0 to System.High(FItems) do
  begin
    LC := TextCompare(FItems[LI].Uri, AUri);
    if (LC > 0) or ((LC = 0) and (FItems[LI].StartByte >= AByte)) then
      Exit(LI);
  end;
  Result := System.Length(FItems);
end;

function TEditorProblems.PositionOf(const AUri: string; AByte: Int64): Integer;
begin
  Result := PositionIndex(AUri, AByte);
end;

function TEditorProblems.StepFrom(const AUri: string; AByte: Int64;
  ADelta: Integer): Integer;
var
  LN, LI: Integer;
begin
  Rebuild;
  LN := System.Length(FItems);
  if LN <= 0 then
    Exit(-1);
  if ADelta > 0 then
  begin
    LI := PositionIndex(AUri, AByte + 1);
    if LI >= LN then
      LI := 0;
  end
  else if ADelta < 0 then
  begin
    LI := PositionIndex(AUri, AByte) - 1;
    if LI < 0 then
      LI := LN - 1;
  end
  else
  begin
    LI := PositionIndex(AUri, AByte);
    if LI >= LN then
      LI := 0;
  end;
  Result := LI;
end;

function TEditorProblems.InitialIndex(const AUri: string;
  AByte: Int64): Integer;
begin
  Result := PositionIndex(AUri, AByte);
  if Result >= System.Length(FItems) then
    Result := 0;
end;

function EditorProblemUriToPath(const AUri: string): string;
var
  LRest, LPath: string;
  LSlash: Integer;
begin
  Result := '';
  { URI scheme 按 RFC 大小写不敏感；与 locations/edits 的 file:// 解析器
    同口径用 LowerCase 判前缀（只作用于 scheme，不动 path 的大小写）。 }
  if (System.Length(AUri) < 7) or
    (LowerCase(System.Copy(AUri, 1, 7)) <> 'file://') then
    Exit;
  LRest := System.Copy(AUri, 8, MaxInt);
  if System.Length(LRest) < 1 then
    Exit;
  if LRest[1] = '/' then
    LPath := LRest
  else
  begin
    { file://localhost/path：空 host 已由上面的 '/' 分支覆盖。远端 host
      无法映射到本地编辑器（fail-soft 返回空，面板保留 URI 行文）。 }
    LSlash := System.Pos('/', LRest);
    if LSlash < 2 then
      Exit;
    if System.Copy(LRest, 1, LSlash - 1) <> 'localhost' then
      Exit;
    LPath := System.Copy(LRest, LSlash, MaxInt);
  end;
  if System.Length(LPath) < 1 then
    Exit;
  Result := PercentDecode(LPath);
  { Windows：file:///C:/x → /C:/x → C:/x（RFC 8089 盘符形）。 }
  if (System.Length(Result) >= 3) and (Result[1] = '/') and
    (Result[3] = ':') and
    (((Result[2] >= 'A') and (Result[2] <= 'Z')) or
     ((Result[2] >= 'a') and (Result[2] <= 'z'))) then
    Result := System.Copy(Result, 2, MaxInt);
end;

function EditorProblemLineCol(const P: TEditorProblem): string;
begin
  Result := IntToStr(P.Line + 1) + ':' + IntToStr(P.Character + 1);
end;

function EditorProblemRowText(const P: TEditorProblem;
  const ACurrentUri: string): string;
var
  LPrefix: string;
begin
  if (ACurrentUri = '') or (P.Uri <> ACurrentUri) then
  begin
    LPrefix := P.Path;
    if LPrefix = '' then
      LPrefix := P.Uri;
    LPrefix := ExtractFileName(LPrefix);
    if LPrefix <> '' then
      LPrefix := LPrefix + ':';
  end
  else
    LPrefix := '';
  Result := LPrefix + EditorProblemLineCol(P);
  if P.Message <> '' then
    Result := Result + '  ' + P.Message;
  if P.Source <> '' then
  begin
    Result := Result + '  [' + P.Source;
    if P.Code <> '' then
      Result := Result + ' ' + P.Code;
    Result := Result + ']';
  end
  else if P.Code <> '' then
    Result := Result + '  [' + P.Code + ']';
end;

function EditorProblemTitle(ACount, ATotal: Integer;
  AMask: TEditorProblemSeverities): string;
var
  LMask: string;
begin
  Result := ' 问题 · ' + IntToStr(ACount);
  if ACount <> ATotal then
    Result := Result + '/' + IntToStr(ATotal);
  Result := Result + ' 条';
  if AMask <> EditorProblemAllSeverities then
  begin
    LMask := '';
    if edsError in AMask then
      LMask := LMask + 'E';
    if edsWarning in AMask then
      LMask := LMask + 'W';
    if edsInformation in AMask then
      LMask := LMask + 'I';
    if edsHint in AMask then
      LMask := LMask + 'H';
    if LMask = '' then
      LMask := '-';
    Result := Result + ' · ' + LMask;
  end;
end;

function EditorProblemEmptyText(AHasAnyDiagnostic: Boolean): string;
begin
  if AHasAnyDiagnostic then
    Result := '无匹配问题 · 1-4 调整筛选'
  else
    Result := '无诊断';
end;

end.
