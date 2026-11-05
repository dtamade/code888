unit code888.tui.editor.complete;

{ E5-T1 — 编辑页补全/提示纯内核（docs/plans/tui-editor-intelligence.md）。

  归属：编辑页智能层的**决策单源**——caret token 切分、候选评分/收集/过滤、
  接受区间写出、参数提示声明解析。零 IO、零线程、零 UI 依赖，供
  `code888.tui.session.editor` 消费，门测直测本单元。

  持有什么：无状态；所有输入经参数，所有输出经返回值/out 参数。

  三仓对照（E5 设计 §1）：单活跃弹层与 token 抑制取 codex
  `popup_state.rs` 的 DismissedToken 语义；模糊匹配与选中窗口取
  opencode `autocomplete.tsx` 的 fuzzysort/moveSelection；显式替换区间
  与固定可见行取 grok-build `completion_dropdown.rs` 的
  replace_range/MAX_VISIBLE_ROWS。

  复用说明：Pascal 关键字表 + 缓冲区标识符 + E6-A 内置片段表三源；评分/
  排序/过滤/写出全部集中本单元，UI 不写第二套匹配器。片段不做 Tab 跳转：
  接受时一次插入模板全文，caret 落在模板内首个占位点（顺序插入简化）。 }

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  { 单次补全候选上限（弹层滚动与排序成本封顶）。 }
  CODE888_TUI_EDIT_COMPLETE_MAX = 200;
  { 单次补全请求的视口行半径（T2.6：无全局字节帽；caret 行前后各 N 行）。 }
  CODE888_TUI_EDIT_COMPLETE_VIEW_LINES = 512;
  { T2.7 自动补全单行门限：长行打字不每键重扫整行；超过此长度仍可
    Ctrl+Space 手动建索引（显式请求，不占键入热路径）。 }
  CODE888_TUI_EDIT_COMPLETE_AUTO_MAX_LINE_BYTES = 65536;
  { 参数提示回看窗（字节）：只在 caret 附近找未闭合 '('，不整篇回扫。 }
  CODE888_TUI_EDIT_SIGNATURE_BACK = 4096;
  { 参数提示声明列表显示上限（显示宽另由页脚 ClipToWidth 截断）。 }
  CODE888_TUI_EDIT_SIGNATURE_MAX = 160;

type
  { 候选来源：本刀既有关键字与缓冲区词，E6-A 增片段（纯表）。 }
  TEditorCompletionKind = (eckKeyword, eckBuffer, eckSnippet);

  TEditorCompletionEntry = record
    Text: string;        { 弹层展示与匹配标签；片段为单行标签 }
    Detail: string;
    Kind: TEditorCompletionKind;
    Body: string;        { 片段插入体；非片段为空 = 用 Text }
    CaretOffset: Integer; { 片段插入后 caret 相对插入体起点的字节偏移；<0 = 末尾 }
  end;
  TEditorCompletionEntryArray = array of TEditorCompletionEntry;

  { caret 左侧标识符 token：Start = 0-based UTF-8 字节偏移，
    [Start, Start+Len) 为待替换前缀。Active=False 时 Start=ACaret、Len=0
    （手动补全可在空白处插入）。 }
  TEditorCompletionToken = record
    Active: Boolean;
    Start: Integer;
    Len: Integer;
  end;

  { 索引内单行词条：Start = 行内 0-based 字节偏移（跳过 caret 当前 token 用）。 }
  TCompletionWord = record
    Text: string;
    Start: Integer;
  end;
  TCompletionWordArray = array of TCompletionWord;

  { T2.6 补全索引：逐行存词条 + 行版本。调用方只在行版本变化时重扫该行；
    Collect 只扫 caret 行窗口（视口上限），不再有 262144 全文字节帽。 }
  TCompletionIndex = class
  private
    FTag: Int64;
    FVersions: array of Int64;
    FLines: array of TCompletionWordArray;
    FWordTotal: Integer;
  public
    procedure Reset(ATag: Int64; ALineCount: Integer);
    function NeedsReset(ATag: Int64; ALineCount: Integer): Boolean;
    function NeedsLine(ARow: Integer; AVersion: Int64): Boolean;
    procedure UpdateLine(ARow: Integer; AVersion: Int64;
      const AText: string);
    { T2.9 编辑跨度增量：按 `TEditorEditSpan` 的 (Row, RemovedLines,
      InsertedLines) 平移尾部条目并把新兴行区间置为待扫（版本 -1）。
      只 O(尾部行数) 搬指针，不再每键对全文件逐行取 LineVersion。 }
    procedure ApplyEdit(ARow, ARemovedLines, ARInsertedLines: Integer);
    procedure Collect(const APrefix: string; AMax: Integer;
      AFromRow, AToRow, ASkipRow, ASkipStart, ASkipLen: Integer;
      out AEntries: TEditorCompletionEntryArray);
    property WordTotal: Integer read FWordTotal;
  end;

{ 整行标识符词条（行内唯一、大小写不敏感去重；长度 2..64、首字符为
  标识符起始）。按出现顺序返回，Start = 行内 0-based 字节偏移。 }
function EditorCompletionWordsOfLine(const AText: string): TCompletionWordArray;

{ ASCII 标识符字节（Pascal 标识符面；非 ASCII 字节视为分隔符）。 }
function EditorIdentChar(ACh: AnsiChar): Boolean; inline;

{ caret 左侧连续标识符 token；越界 caret 先钳到 [0, Length(AText)]。 }
function EditorCompletionTokenAt(const AText: string;
  ACaret: Integer): TEditorCompletionToken;

{ 候选评分：空前缀 = 0（全量）；大小写敏感前缀 > 大小写不敏感前缀 >
  长度 ≥2 的子序列模糊匹配；不匹配 = -1。分数只用于排序，无持久语义。 }
function EditorCompletionScore(const ACandidate, APrefix: string): Integer;

{ 收集候选（关键字 + 缓冲区词 + 片段）：扫描完整输入（T2.6 起无全局字节帽；
  编辑页生产路径走 `TCompletionIndex`，不复制全文）；同一标识符大小写不敏感
  去重；结果为评分降序、关键字优先、片段次之、缓冲词最后，短标签优先、
  字典序，最多 AMax 条（≤0 用缺省上限）。 }
procedure EditorCompletionCollect(const AText, APrefix: string; ACaret,
  AMax: Integer; out AEntries: TEditorCompletionEntryArray);

{ 在已建源快照内按新前缀重过滤（弹层打字路径；不重扫文本）。
  `AEntries` 可与 `ASource` 同变量（原地收窄）：结果在末尾一次性写出。 }
procedure EditorCompletionFilter(const ASource: TEditorCompletionEntryArray;
  const APrefix: string; AMax: Integer;
  var AEntries: TEditorCompletionEntryArray);

{ 接受候选：把 token 区间替换为候选文本；片段用 Body 并落到 CaretOffset
  （越界/空 Body 回退末尾）；返回新全文与 caret（单撤销步由调用方
  `ReplaceContent` 落）。越界 token 返回 False。`ANewText` 必须是
  与 `AText` 不同的变量（out 参数在入口先终结，别名会丢输入）。 }
function EditorCompletionApply(const AText: string;
  const AToken: TEditorCompletionToken; const AEntry: TEditorCompletionEntry;
  out ANewText: string; out ANewCaret: Integer): Boolean;

{ 参数提示上下文：caret 在某个未闭合 '(' 内 → 回溯 '(' 前的标识符名，
  并给出当前实参序号（1-based，顶层 ',' 计数，忽略嵌套 ()/[] 与字符串/注释）。 }
function EditorSignatureContext(const AText: string; ACaret: Integer;
  out AName: string; out AParamIndex: Integer): Boolean;

{ 参数提示声明：在本文件找 `procedure/function/constructor/destructor/
  operator Name(...)` 的形参列表；空白折叠为单空格；找不到返回空串。 }
function EditorSignatureParams(const AText: string; const AName: string): string;

{ 参数提示行文：`Name(params) · i/n`；无参显示 `Name()`。 }
function EditorSignatureFormat(const AName, AParams: string;
  AParamIndex: Integer): string;

implementation

uses
  nextpas.core.text.ascii,
  nextpas.core.text.conv;

const
  kKeywordN = 83;
  kKeywords: array[0..kKeywordN - 1] of string = (
    'and', 'array', 'as', 'asm', 'begin', 'break', 'case', 'class', 'const',
    'constructor', 'continue', 'destructor', 'div', 'do', 'downto', 'else',
    'end', 'except', 'exit', 'false', 'file', 'finalization', 'finally',
    'for', 'function', 'goto', 'if', 'implementation', 'in', 'inherited',
    'initialization', 'inline', 'interface', 'is', 'label', 'library',
    'mod', 'nil', 'not', 'object', 'of', 'on', 'operator', 'or', 'out',
    'packed', 'procedure', 'program', 'property', 'raise', 'record',
    'repeat', 'result', 'self', 'set', 'shl', 'shr', 'string', 'then',
    'to', 'true', 'try', 'type', 'unit', 'until', 'uses', 'var', 'while',
    'with', 'xor', 'integer', 'int64', 'longint', 'boolean', 'byte', 'word',
    'cardinal', 'qword', 'single', 'double', 'extended', 'char', 'ansistring');

const
  { E6-A 内置片段（Pascal 语言族）：标签单行展示/匹配，Body 为插入体，
    CaretOffset 为接受后 caret 相对 Body 起点的字节偏移（首个占位点）。
    不做 Tab stop 跳转；与关键字同前缀时关键字优先。 }
  kSnippetN = 4;
  kSnippetLabels: array[0..kSnippetN - 1] of string = (
    'if … then', 'for … do', 'while … do', 'procedure …');
  kSnippetBodies: array[0..kSnippetN - 1] of string = (
    'if  then'#10'begin'#10'  '#10'end;',
    'for  do'#10'begin'#10'  '#10'end;',
    'while  do'#10'begin'#10'  '#10'end;',
    'procedure '#10'begin'#10'  '#10'end;');
  kSnippetCarets: array[0..kSnippetN - 1] of Integer = (3, 4, 6, 10);

type
  TCand = record
    Entry: TEditorCompletionEntry;
    Score: Integer;
  end;
  TCandArray = array of TCand;
  TWordSet = record
    { 槽位字符串是唯一所有者；比较走 `Ptr` + `Lens`，避免按元素取字符串
      参数时编译器生成受管临时（每次查表一次 refcount 收尾）。 }
    Keys: array of string;
    Lens: array of Integer;
    Used: array of Boolean;
    Count: Integer;
  end;

function EditorIdentChar(ACh: AnsiChar): Boolean; inline;
begin
  Result := ((ACh >= 'a') and (ACh <= 'z')) or
    ((ACh >= 'A') and (ACh <= 'Z')) or
    ((ACh >= '0') and (ACh <= '9')) or (ACh = '_');
end;

function EditorIdentStart(ACh: AnsiChar): Boolean; inline;
begin
  Result := ((ACh >= 'a') and (ACh <= 'z')) or
    ((ACh >= 'A') and (ACh <= 'Z')) or (ACh = '_');
end;

var
  { 热循环用字符类表：256 KiB 扫描下逐字节函数调用是主要成本。表与
    `EditorIdentChar`/`EditorIdentStart` 同判据（initialization 建一次）。 }
  GIdentChar: array[0..255] of Boolean;
  GIdentStart: array[0..255] of Boolean;
  GLowerByte: array[0..255] of Byte;

procedure InitIdentTables;
var
  LI: Integer;
begin
  for LI := 0 to 255 do
  begin
    GIdentChar[LI] := ((LI >= Ord('a')) and (LI <= Ord('z'))) or
      ((LI >= Ord('A')) and (LI <= Ord('Z'))) or
      ((LI >= Ord('0')) and (LI <= Ord('9'))) or (LI = Ord('_'));
    GIdentStart[LI] := ((LI >= Ord('a')) and (LI <= Ord('z'))) or
      ((LI >= Ord('A')) and (LI <= Ord('Z'))) or (LI = Ord('_'));
    if (LI >= Ord('A')) and (LI <= Ord('Z')) then
      GLowerByte[LI] := LI + 32
    else
      GLowerByte[LI] := LI;
  end;
end;

function LowerAscii(ACh: AnsiChar): AnsiChar; inline;
begin
  if (ACh >= 'A') and (ACh <= 'Z') then
    Result := AnsiChar(Ord(ACh) + 32)
  else
    Result := ACh;
end;

{ 大小写不敏感字典序；相等时返回 0。 }
function CiCompare(const A, B: string): Integer;
var
  LI, LN: Integer;
  LA, LB: AnsiChar;
begin
  LN := System.Length(A);
  if System.Length(B) < LN then
    LN := System.Length(B);
  for LI := 1 to LN do
  begin
    LA := LowerAscii(A[LI]);
    LB := LowerAscii(B[LI]);
    if LA < LB then
      Exit(-1);
    if LA > LB then
      Exit(1);
  end;
  Result := System.Length(A) - System.Length(B);
end;

function IsWordBoundary(const AText: string; APos: Integer): Boolean;
begin
  if APos <= 1 then
    Exit(True);
  Result := (not EditorIdentChar(AText[APos - 1])) or
    ((AText[APos - 1] >= 'a') and (AText[APos - 1] <= 'z') and
    (AText[APos] >= 'A') and (AText[APos] <= 'Z'));
end;

{ 切片评分：与 `EditorCompletionScore` 同一判据，但直接读 `AText[APos..]`，
  不复制候选串——256 KiB 扫描下每个词一次 Copy 是主要热成本。 }
function ScoreSpan(const AText: string; APos, ALen: Integer;
  const APrefix: string): Integer;
var
  LI, LJ, LGaps, LRun, LPrefixLen: Integer;
  LPrev: Integer;
  LPC, LPRef: PAnsiChar;
begin
  LPrefixLen := System.Length(APrefix);
  if LPrefixLen = 0 then
    Exit(0);
  if ALen < LPrefixLen then
    Exit(-1);
  LPC := PAnsiChar(AText) + APos - 1;
  LPRef := PAnsiChar(APrefix);
  { 大小写敏感前缀：最高档。 }
  LI := 0;
  while (LI < LPrefixLen) and (LPC[LI] = LPRef[LI]) do
    Inc(LI);
  if LI >= LPrefixLen then
    Exit(10000 - ALen);
  { 大小写不敏感前缀：次高档。 }
  LI := 0;
  while (LI < LPrefixLen) and
    (GLowerByte[Byte(LPC[LI])] = GLowerByte[Byte(LPRef[LI])]) do
    Inc(LI);
  if LI >= LPrefixLen then
    Exit(8000 - ALen);
  { 单字符前缀不做子序列模糊：否则几乎所有词都命中，噪音压过前缀。 }
  if LPrefixLen < 2 then
    Exit(-1);
  { 子序列模糊：逐字符匹配 + 起始/词界/连续加成 - 跳跃惩罚。 }
  LJ := 0;
  LPrev := -1;
  LGaps := 0;
  LRun := 0;
  Result := 200;
  for LI := 0 to ALen - 1 do
  begin
    if GLowerByte[Byte(LPC[LI])] = GLowerByte[Byte(LPRef[LJ])] then
    begin
      Inc(Result, 100);
      if LI = 0 then
        Inc(Result, 40)
      else if IsWordBoundary(AText, APos + LI) then
        Inc(Result, 25);
      if (LPrev >= 0) and (LI = LPrev + 1) then
      begin
        Inc(LRun);
        if LRun <= 3 then
          Inc(Result, 15);
      end
      else
        LRun := 0;
      LPrev := LI;
      Inc(LJ);
      if LJ >= LPrefixLen then
        Break;
    end
    else if LPrev >= 0 then
    begin
      Inc(LGaps);
      if LGaps <= 50 then
        Dec(Result, 2);
    end;
  end;
  if LJ < LPrefixLen then
    Exit(-1);
end;

function EditorCompletionScore(const ACandidate, APrefix: string): Integer;
begin
  Result := ScoreSpan(ACandidate, 1, System.Length(ACandidate), APrefix);
end;

{ 前缀专用评分（缓冲扫描面）：只认大小写敏感/不敏感前缀。256 KiB 窗口下
  逐词跑子序列模糊会让自动开面超预算；模糊仍用于关键字表与 200 条源快照
  过滤（`EditorCompletionFilter` 走 `EditorCompletionScore`）。 }
function ScorePrefixSpan(const AText: string; APos, ALen: Integer;
  const APrefix: string): Integer; inline;
var
  LI, LPrefixLen: Integer;
  LPC, LPRef: PAnsiChar;
begin
  LPrefixLen := System.Length(APrefix);
  if LPrefixLen = 0 then
    Exit(0);
  if ALen < LPrefixLen then
    Exit(-1);
  LPC := PAnsiChar(AText) + APos - 1;
  LPRef := PAnsiChar(APrefix);
  LI := 0;
  while (LI < LPrefixLen) and (LPC[LI] = LPRef[LI]) do
    Inc(LI);
  if LI >= LPrefixLen then
    Exit(10000 - ALen);
  LI := 0;
  while (LI < LPrefixLen) and
    (GLowerByte[Byte(LPC[LI])] = GLowerByte[Byte(LPRef[LI])]) do
    Inc(LI);
  if LI >= LPrefixLen then
    Exit(8000 - ALen);
  Result := -1;
end;

function Better(const A, B: TCand): Boolean;
var
  LCmp: Integer;

  function KindRank(AKind: TEditorCompletionKind): Integer; inline;
  begin
    case AKind of
      eckKeyword: Result := 0;
      eckSnippet: Result := 1;
    else
      Result := 2;
    end;
  end;

begin
  if A.Score <> B.Score then
    Exit(A.Score > B.Score);
  if A.Entry.Kind <> B.Entry.Kind then
    Exit(KindRank(A.Entry.Kind) < KindRank(B.Entry.Kind));
  if System.Length(A.Entry.Text) <> System.Length(B.Entry.Text) then
    Exit(System.Length(A.Entry.Text) < System.Length(B.Entry.Text));
  LCmp := CiCompare(A.Entry.Text, B.Entry.Text);
  if LCmp <> 0 then
    Exit(LCmp < 0);
  Result := A.Entry.Text < B.Entry.Text;
end;

procedure SortCands(var A: TCandArray; L, R: Integer);
var
  LI, LJ: Integer;
  LP, LTmp: TCand;
begin
  if L >= R then
    Exit;
  LI := L;
  LJ := R;
  LP := A[L + (R - L) div 2];
  repeat
    while Better(A[LI], LP) do
      Inc(LI);
    while Better(LP, A[LJ]) do
      Dec(LJ);
    if LI <= LJ then
    begin
      LTmp := A[LI];
      A[LI] := A[LJ];
      A[LJ] := LTmp;
      Inc(LI);
      Dec(LJ);
    end;
  until LI > LJ;
  if L < LJ then
    SortCands(A, L, LJ);
  if LI < R then
    SortCands(A, LI, R);
end;

procedure WordSetInit(out ASet: TWordSet; ASize: Integer);
begin
  System.SetLength(ASet.Keys, ASize);
  System.SetLength(ASet.Lens, ASize);
  System.SetLength(ASet.Used, ASize);
  ASet.Count := 0;
end;

{ 直接对缓冲区间做大小写不敏感 FNV-1a：候选去重不该为每个词先分配字符串
  再走 ansistring 哈希/比较（256 KiB 窗口下重复词远多于新词）。 }
function CiHashSpan(const AText: string; APos, ALen: Integer): LongWord; inline;
var
  LI: Integer;
  LPC: PAnsiChar;
begin
  Result := 2166136261;
  LPC := PAnsiChar(AText) + APos - 1;
  for LI := 0 to ALen - 1 do
    Result := (Result xor GLowerByte[Byte(LPC[LI])]) * 16777619;
end;

function CiEqualSpan(const AWord: PAnsiChar; AWordLen: Integer;
  const AText: string; APos, ALen: Integer): Boolean; inline;
var
  LI: Integer;
  LPC: PAnsiChar;
begin
  if AWordLen <> ALen then
    Exit(False);
  LPC := PAnsiChar(AText) + APos - 1;
  for LI := 0 to ALen - 1 do
    if GLowerByte[Byte(AWord[LI])] <> GLowerByte[Byte(LPC[LI])] then
      Exit(False);
  Result := True;
end;

{ 返回 True = 新词入集；False = 已存在或表满。表满后按「已见」处理：宁可
  丢新词也不放重复词进候选数组——否则空前缀下重复词可把待排序集合撑到
  万级，排序成本反超扫描（实测 3.8ms → 53ms）。 }
function WordSetAddSpan(var ASet: TWordSet; const AText: string;
  APos, ALen: Integer): Boolean; inline;
var
  LH, LI, LN: Integer;
begin
  LN := System.Length(ASet.Keys);
  if LN = 0 then
    Exit(True);
  if ASet.Count * 2 >= LN then
    Exit(False);
  LH := Integer(CiHashSpan(AText, APos, ALen)) and (LN - 1);
  LI := 0;
  while (LI < LN) and ASet.Used[LH] do
  begin
    if CiEqualSpan(PAnsiChar(ASet.Keys[LH]), ASet.Lens[LH], AText, APos, ALen) then
      Exit(False);
    LH := (LH + 1) and (LN - 1);
    Inc(LI);
  end;
  ASet.Used[LH] := True;
  ASet.Lens[LH] := ALen;
  ASet.Keys[LH] := System.Copy(AText, APos, ALen);
  Inc(ASet.Count);
  Result := True;
end;

function WordSetAdd(var ASet: TWordSet; const AWord: string): Boolean;
begin
  Result := WordSetAddSpan(ASet, AWord, 1, System.Length(AWord));
end;

procedure AppendCand(var A: TCandArray; var AN: Integer;
  const AText, ADetail: string; AKind: TEditorCompletionKind; AScore: Integer);
var
  LCap: Integer;
begin
  LCap := System.Length(A);
  if AN >= LCap then
  begin
    if LCap = 0 then
      LCap := 32
    else
      LCap := LCap * 2;
    System.SetLength(A, LCap);
  end;
  A[AN].Entry.Text := AText;
  A[AN].Entry.Detail := ADetail;
  A[AN].Entry.Kind := AKind;
  A[AN].Entry.Body := '';
  A[AN].Entry.CaretOffset := 0;
  A[AN].Score := AScore;
  Inc(AN);
end;

procedure FinishCands(var A: TCandArray; AN, AMax: Integer;
  out AEntries: TEditorCompletionEntryArray);
var
  LI, LKeep: Integer;
begin
  AEntries := nil;
  if AN <= 0 then
    Exit;
  SortCands(A, 0, AN - 1);
  { 排序后同文本同来源必然相邻：先压实去重再截断。长窗口下 `WordSetAdd`
    表满只保上限不保精度（见其注记），此处兜底，避免重复词挤占前 AMax 名额。 }
  LKeep := 1;
  for LI := 1 to AN - 1 do
    if (A[LI].Entry.Text <> A[LKeep - 1].Entry.Text) or
      (A[LI].Entry.Kind <> A[LKeep - 1].Entry.Kind) then
    begin
      if LKeep <> LI then
        A[LKeep] := A[LI];
      Inc(LKeep);
    end;
  AN := LKeep;
  if AMax <= 0 then
    AMax := CODE888_TUI_EDIT_COMPLETE_MAX;
  if AN < AMax then
    AMax := AN;
  System.SetLength(AEntries, AMax);
  for LI := 0 to AMax - 1 do
    AEntries[LI] := A[LI].Entry;
end;

{ 整行词条提取：最大标识符 run，首字符须为标识符起始；长度 2..64；
  行内大小写不敏感去重。表满（>32768 唯一词）后只保已收词，仍扫完整行。 }
function EditorCompletionWordsOfLine(const AText: string): TCompletionWordArray;
var
  LSet: TWordSet;
  LSetSize, LI, LN, LStart, LRun: Integer;
  LPC: PAnsiChar;
begin
  Result := nil;
  LN := System.Length(AText);
  if LN < 2 then
    Exit;
  LSetSize := 64;
  while LSetSize < ((LN div 6) + 16) * 2 do
    LSetSize := LSetSize * 2;
  if LSetSize > 65536 then
    LSetSize := 65536;
  WordSetInit(LSet, LSetSize);
  LPC := PAnsiChar(AText);
  LI := 0;
  while LI < LN do
  begin
    while (LI < LN) and (not GIdentChar[Byte(LPC[LI])]) do
      Inc(LI);
    LStart := LI;
    while (LI < LN) and GIdentChar[Byte(LPC[LI])] do
      Inc(LI);
    LRun := LI - LStart;
    if (LRun >= 2) and (LRun <= 64) and
      GIdentStart[Byte(LPC[LStart])] then
      if WordSetAddSpan(LSet, AText, LStart + 1, LRun) then
      begin
        System.SetLength(Result, System.Length(Result) + 1);
        Result[System.Length(Result) - 1].Text :=
          System.Copy(AText, LStart + 1, LRun);
        Result[System.Length(Result) - 1].Start := LStart;
      end;
  end;
end;

{ 关键字 + 片段（评分/排序与原收集器同一单源）。 }
procedure AppendStaticCands(const APrefix: string; var A: TCandArray;
  var AN: Integer);
var
  LI, LScore: Integer;
begin
  for LI := 0 to kKeywordN - 1 do
  begin
    LScore := EditorCompletionScore(kKeywords[LI], APrefix);
    if LScore >= 0 then
      AppendCand(A, AN, kKeywords[LI], 'kw', eckKeyword, LScore);
  end;
  for LI := 0 to kSnippetN - 1 do
  begin
    LScore := EditorCompletionScore(kSnippetLabels[LI], APrefix);
    if LScore >= 0 then
    begin
      AppendCand(A, AN, kSnippetLabels[LI], 'snip', eckSnippet, LScore);
      A[AN - 1].Entry.Body := kSnippetBodies[LI];
      A[AN - 1].Entry.CaretOffset := kSnippetCarets[LI];
    end;
  end;
end;

{ 缓冲词前缀分（与 ScorePrefixSpan 同口径，字符串面）：精确大小写优先，
  其次 ASCII 折叠；不做子序列模糊。 }
function ScoreWordPrefix(const AWord, APrefix: string): Integer;
var
  LI, LPrefixLen: Integer;
begin
  LPrefixLen := System.Length(APrefix);
  if LPrefixLen = 0 then
    Exit(0);
  if System.Length(AWord) < LPrefixLen then
    Exit(-1);
  LI := 1;
  while (LI <= LPrefixLen) and (AWord[LI] = APrefix[LI]) do
    Inc(LI);
  if LI > LPrefixLen then
    Exit(10000 - System.Length(AWord));
  LI := 1;
  while (LI <= LPrefixLen) and
    (GLowerByte[Byte(AWord[LI])] = GLowerByte[Byte(APrefix[LI])]) do
    Inc(LI);
  if LI > LPrefixLen then
    Exit(8000 - System.Length(AWord));
  Result := -1;
end;

procedure TCompletionIndex.Reset(ATag: Int64; ALineCount: Integer);
var
  LI: Integer;
begin
  FTag := ATag;
  FWordTotal := 0;
  System.SetLength(FVersions, ALineCount);
  System.SetLength(FLines, ALineCount);
  for LI := 0 to ALineCount - 1 do
  begin
    FVersions[LI] := -1;
    FLines[LI] := nil;
  end;
end;

function TCompletionIndex.NeedsReset(ATag: Int64; ALineCount: Integer): Boolean;
begin
  Result := (FTag <> ATag) or (System.Length(FVersions) <> ALineCount);
end;

function TCompletionIndex.NeedsLine(ARow: Integer; AVersion: Int64): Boolean;
begin
  Result := (ARow < 0) or (ARow >= System.Length(FVersions)) or
    (FVersions[ARow] <> AVersion);
end;

procedure TCompletionIndex.UpdateLine(ARow: Integer; AVersion: Int64;
  const AText: string);
var
  LWords: TCompletionWordArray;
begin
  if (ARow < 0) or (ARow >= System.Length(FVersions)) then
    Exit;
  Dec(FWordTotal, System.Length(FLines[ARow]));
  LWords := EditorCompletionWordsOfLine(AText);
  FLines[ARow] := LWords;
  FVersions[ARow] := AVersion;
  Inc(FWordTotal, System.Length(LWords));
end;

procedure TCompletionIndex.ApplyEdit(ARow, ARemovedLines,
  ARInsertedLines: Integer);
var
  LOldLen, LNewLen, LKeep, LI: Integer;
begin
  LOldLen := System.Length(FVersions);
  if ARow < 0 then
    ARow := 0
  else if ARow > LOldLen then
    ARow := LOldLen;
  if ARemovedLines < 0 then
    ARemovedLines := 0;
  if ARInsertedLines < 0 then
    ARInsertedLines := 0;
  if ARow + ARemovedLines + 1 > LOldLen then
    ARemovedLines := LOldLen - ARow - 1;
  if ARemovedLines < 0 then
    ARemovedLines := 0;
  { 被替换旧行 = [ARow, ARow+RemovedLines]（含端点，共 RemovedLines+1 行）
    的词数先扣掉；新兴行由后续 UpdateLine 再计。 }
  for LI := ARow to ARow + ARemovedLines do
    Dec(FWordTotal, System.Length(FLines[LI]));
  LNewLen := LOldLen - ARemovedLines + ARInsertedLines;
  { 尾部：旧 [ARow+RemovedLines+1, LOldLen) → 新 [ARow+InsertedLines+1,
    LNewLen)。托管数组只能逐项引用赋值；增长先扩容、收缩后截断，
    避免先释放尾部再读源下标。 }
  LKeep := LOldLen - (ARow + ARemovedLines + 1);
  if (LKeep > 0) and (ARemovedLines <> ARInsertedLines) then
  begin
    if LNewLen > LOldLen then
    begin
      System.SetLength(FVersions, LNewLen);
      System.SetLength(FLines, LNewLen);
      for LI := LKeep - 1 downto 0 do
      begin
        FLines[ARow + ARInsertedLines + 1 + LI] :=
          FLines[ARow + ARemovedLines + 1 + LI];
        FVersions[ARow + ARInsertedLines + 1 + LI] :=
          FVersions[ARow + ARemovedLines + 1 + LI];
      end;
    end
    else
    begin
      for LI := 0 to LKeep - 1 do
      begin
        FLines[ARow + ARInsertedLines + 1 + LI] :=
          FLines[ARow + ARemovedLines + 1 + LI];
        FVersions[ARow + ARInsertedLines + 1 + LI] :=
          FVersions[ARow + ARemovedLines + 1 + LI];
      end;
      if LNewLen <> LOldLen then
      begin
        System.SetLength(FVersions, LNewLen);
        System.SetLength(FLines, LNewLen);
      end;
    end;
  end
  else if LNewLen <> LOldLen then
  begin
    System.SetLength(FVersions, LNewLen);
    System.SetLength(FLines, LNewLen);
  end;
  { 新兴行区间置脏：版本 -1、词条 nil；FWordTotal 已扣旧行。 }
  for LI := ARow to ARow + ARInsertedLines do
  begin
    if (LI >= 0) and (LI < LNewLen) then
    begin
      FLines[LI] := nil;
      FVersions[LI] := -1;
    end;
  end;
end;

procedure TCompletionIndex.Collect(const APrefix: string; AMax: Integer;
  AFromRow, AToRow, ASkipRow, ASkipStart, ASkipLen: Integer;
  out AEntries: TEditorCompletionEntryArray);
var
  LCand: TCandArray;
  LN, LI, LJ, LSetSize, LScore, LPrefixLen, LFirstLower: Integer;
  LSet: TWordSet;
  LWord: TCompletionWord;
  LLast: Integer;
begin
  LCand := nil;
  LN := 0;
  AppendStaticCands(APrefix, LCand, LN);
  LSetSize := 4096;
  WordSetInit(LSet, LSetSize);
  for LI := 0 to kKeywordN - 1 do
    WordSetAdd(LSet, kKeywords[LI]);
  LPrefixLen := System.Length(APrefix);
  if LPrefixLen > 0 then
    LFirstLower := GLowerByte[Byte(APrefix[1])]
  else
    LFirstLower := -1;
  if AFromRow < 0 then
    AFromRow := 0;
  LLast := System.Length(FLines) - 1;
  if AToRow > LLast then
    AToRow := LLast;
  for LI := AFromRow to AToRow do
  begin
    if (LI < 0) or (LI > LLast) then
      Continue;
    for LJ := 0 to System.Length(FLines[LI]) - 1 do
    begin
      LWord := FLines[LI][LJ];
      if (ASkipLen > 0) and (LI = ASkipRow) and
        (LWord.Start = ASkipStart) then
        Continue;
      if (LPrefixLen > 0) and
        ((System.Length(LWord.Text) < LPrefixLen) or
         (GLowerByte[Byte(LWord.Text[1])] <> LFirstLower)) then
        Continue;
      LScore := ScoreWordPrefix(LWord.Text, APrefix);
      if (LScore >= 0) and WordSetAdd(LSet, LWord.Text) then
        AppendCand(LCand, LN, LWord.Text, 'buf', eckBuffer, LScore);
    end;
  end;
  FinishCands(LCand, LN, AMax, AEntries);
end;

function EditorCompletionTokenAt(const AText: string;
  ACaret: Integer): TEditorCompletionToken;
var
  LI: Integer;
begin
  Result.Active := False;
  if ACaret < 0 then
    ACaret := 0
  else if ACaret > System.Length(AText) then
    ACaret := System.Length(AText);
  Result.Start := ACaret;
  Result.Len := 0;
  LI := ACaret;
  while (LI > 0) and EditorIdentChar(AText[LI]) do
    Dec(LI);
  Result.Start := LI;
  Result.Len := ACaret - LI;
  Result.Active := (Result.Len > 0) and
    EditorIdentStart(AText[Result.Start + 1]);
end;

procedure EditorCompletionCollect(const AText, APrefix: string; ACaret,
  AMax: Integer; out AEntries: TEditorCompletionEntryArray);
var
  LCand: TCandArray;
  LN, LI, LX, LFrom, LTo, LWs, LWordLen, LScore: Integer;
  LPrefixLen, LFirstLower: Integer;
  LWord: string;
  LSet: TWordSet;
  LToken: TEditorCompletionToken;
  LPStart, LPStop, LPC, LPWord: PAnsiChar;
begin
  LCand := nil;
  LN := 0;
  LToken := EditorCompletionTokenAt(AText, ACaret);
  LPrefixLen := System.Length(APrefix);
  if LPrefixLen > 0 then
    LFirstLower := GLowerByte[Byte(APrefix[1])]
  else
    LFirstLower := -1;
  AppendStaticCands(APrefix, LCand, LN);
  WordSetInit(LSet, 4096);
  { 关键字先入去重集：缓冲区里出现的 `procedure` 等词不再作为第二候选。 }
  for LI := 0 to kKeywordN - 1 do
    WordSetAdd(LSet, kKeywords[LI]);
  LX := System.Length(AText);
  if LX > 0 then
  begin
    { T2.6：取消 262144 全局字节帽——兼容入口也扫完整篇；编辑页已改走
      `TCompletionIndex`（按行版本增量，不复制全文）。 }
    LFrom := 1;
    LTo := LX;
    LPStart := PAnsiChar(AText);
    LPC := LPStart + (LFrom - 1);
    LPStop := LPStart + (LTo - 1);
    while LPC <= LPStop do
    begin
      while (LPC <= LPStop) and (not GIdentChar[Byte(LPC^)]) do
        Inc(LPC);
      LPWord := LPC;
      while (LPC <= LPStop) and GIdentChar[Byte(LPC^)] do
        Inc(LPC);
      LWordLen := LPC - LPWord;
      LWs := (LPWord - LPStart) + 1;
      if (LWordLen >= 2) and (LWordLen <= 64) and
        GIdentStart[Byte(LPWord^)] then
      begin
        { 跳过 caret 正在编辑的 token 本身。 }
        if not ((LToken.Active) and (LWs = LToken.Start + 1) and
          (LWordLen = LToken.Len)) then
        begin
          { 首字符预筛：前缀命中要求首字符（忽略大小写）相等，绝大多数字
            一次查表即排除，不进评分函数。缓冲扫描只收前缀命中；模糊仍
            由关键字表与快照过滤面承担（见 `ScorePrefixSpan` 注记）。 }
          if (LPrefixLen > 0) and
            ((LWordLen < LPrefixLen) or
             (GLowerByte[Byte(LPWord^)] <> LFirstLower)) then
            LScore := -1
          else
            LScore := ScorePrefixSpan(AText, LWs, LWordLen, APrefix);
          { 先去重再复制：重复词只付一次哈希/比较，不付字符串分配。 }
          if (LScore >= 0) and WordSetAddSpan(LSet, AText, LWs, LWordLen) then
          begin
            LWord := System.Copy(AText, LWs, LWordLen);
            AppendCand(LCand, LN, LWord, 'buf', eckBuffer, LScore);
          end;
        end;
      end;
    end;
  end;
  FinishCands(LCand, LN, AMax, AEntries);
end;

procedure EditorCompletionFilter(const ASource: TEditorCompletionEntryArray;
  const APrefix: string; AMax: Integer;
  var AEntries: TEditorCompletionEntryArray);
var
  LCand: TCandArray;
  LN, LI, LScore: Integer;
begin
  LCand := nil;
  LN := 0;
  for LI := 0 to System.Length(ASource) - 1 do
  begin
    LScore := EditorCompletionScore(ASource[LI].Text, APrefix);
    if LScore >= 0 then
    begin
      System.SetLength(LCand, LN + 1);
      LCand[LN].Entry := ASource[LI];
      LCand[LN].Score := LScore;
      Inc(LN);
    end;
  end;
  FinishCands(LCand, LN, AMax, AEntries);
end;

function EditorCompletionApply(const AText: string;
  const AToken: TEditorCompletionToken; const AEntry: TEditorCompletionEntry;
  out ANewText: string; out ANewCaret: Integer): Boolean;
var
  LLen, LOff: Integer;
  LIns: string;
begin
  ANewText := AText;
  ANewCaret := 0;
  LLen := System.Length(AText);
  if (AToken.Start < 0) or (AToken.Len < 0) or
    (AToken.Start + AToken.Len > LLen) then
    Exit(False);
  if AEntry.Kind = eckSnippet then
  begin
    LIns := AEntry.Body;
    if LIns = '' then
      Exit(False);
    LOff := AEntry.CaretOffset;
    if (LOff < 0) or (LOff > System.Length(LIns)) then
      LOff := System.Length(LIns);
  end
  else
  begin
    LIns := AEntry.Text;
    LOff := System.Length(LIns);
  end;
  ANewText := System.Copy(AText, 1, AToken.Start) + LIns +
    System.Copy(AText, AToken.Start + AToken.Len + 1, LLen);
  ANewCaret := AToken.Start + LOff;
  Result := True;
end;

{ 前向轻量扫描：从窗口起点到 ACaret，跳过字符串/注释，维护括号栈。
  返回栈顶未闭合 '(' 的 1-based 位置（0 = 无）。 }
function OpenParenAt(const AText: string; ACaret, AWindowStart: Integer): Integer;
type
  TScanState = (ssNormal, ssQuote, ssLine, ssBrace, ssParen);
var
  LStack: array[0..63] of Integer;
  LTop, LI, LEnd: Integer;
  LState: TScanState;
  LC, LN: AnsiChar;
begin
  Result := 0;
  LTop := 0;
  LState := ssNormal;
  LI := AWindowStart;
  LEnd := ACaret;
  if LEnd > System.Length(AText) then
    LEnd := System.Length(AText);
  while LI <= LEnd do
  begin
    LC := AText[LI];
    LN := #0;
    if LI < LEnd then
      LN := AText[LI + 1];
    case LState of
      ssQuote:
        if LC = '''' then
        begin
          if LN = '''' then
            Inc(LI)
          else
            LState := ssNormal;
        end;
      ssLine:
        if LC = #10 then
          LState := ssNormal;
      ssBrace:
        if LC = '}' then
          LState := ssNormal;
      ssParen:
        if (LC = '*') and (LN = ')') then
        begin
          LState := ssNormal;
          Inc(LI);
        end;
    else
      case LC of
        '''':
          LState := ssQuote;
        '{':
          LState := ssBrace;
        '/':
          if LN = '/' then
          begin
            LState := ssLine;
            Inc(LI);
          end;
        '(':
          if LN = '*' then
          begin
            LState := ssParen;
            Inc(LI);
          end
          else if LTop < System.Length(LStack) then
          begin
            LStack[LTop] := LI;
            Inc(LTop);
          end;
        ')':
          if LTop > 0 then
            Dec(LTop);
      end;
    end;
    Inc(LI);
  end;
  if LTop > 0 then
    Result := LStack[LTop - 1];
end;

function EditorSignatureContext(const AText: string; ACaret: Integer;
  out AName: string; out AParamIndex: Integer): Boolean;
var
  LOpen, LI, LNameStart, LNameEnd, LDepth, LBrack, LEnd, LFrom: Integer;
  LState: (ssNormal, ssQuote, ssLine, ssBrace, ssParen);
  LC, LN: AnsiChar;
begin
  AName := '';
  AParamIndex := 1;
  Result := False;
  if (ACaret <= 0) or (ACaret > System.Length(AText)) then
    Exit;
  LFrom := ACaret - CODE888_TUI_EDIT_SIGNATURE_BACK;
  if LFrom < 1 then
    LFrom := 1;
  while (LFrom > 1) and (AText[LFrom - 1] <> #10) do
    Dec(LFrom);
  LOpen := OpenParenAt(AText, ACaret, LFrom);
  if LOpen <= 0 then
    Exit;
  LI := LOpen - 1;
  while (LI >= 1) and ((AText[LI] = ' ') or (AText[LI] = #9)) do
    Dec(LI);
  LNameEnd := LI;
  while (LI >= 1) and EditorIdentChar(AText[LI]) do
    Dec(LI);
  LNameStart := LI + 1;
  if (LNameEnd < LNameStart) or (not EditorIdentStart(AText[LNameStart])) then
    Exit;
  AName := System.Copy(AText, LNameStart, LNameEnd - LNameStart + 1);
  { 顶层实参序号：从 '(' 后扫到 caret，跳过字符串/注释与嵌套 ()/[]，
    深度 0 的 ',' 计数（Pascal 调用实参以逗号分隔）。 }
  LDepth := 0;
  LBrack := 0;
  LState := ssNormal;
  LI := LOpen + 1;
  LEnd := ACaret;
  while LI <= LEnd do
  begin
    LC := AText[LI];
    LN := #0;
    if LI < LEnd then
      LN := AText[LI + 1];
    case LState of
      ssQuote:
        if LC = '''' then
        begin
          if LN = '''' then
            Inc(LI)
          else
            LState := ssNormal;
        end;
      ssLine:
        if LC = #10 then
          LState := ssNormal;
      ssBrace:
        if LC = '}' then
          LState := ssNormal;
      ssParen:
        if (LC = '*') and (LN = ')') then
        begin
          LState := ssNormal;
          Inc(LI);
        end;
    else
      case LC of
        '''':
          LState := ssQuote;
        '{':
          LState := ssBrace;
        '/':
          if LN = '/' then
          begin
            LState := ssLine;
            Inc(LI);
          end;
        '(':
          if LN = '*' then
          begin
            LState := ssParen;
            Inc(LI);
          end
          else
            Inc(LDepth);
        ')':
          if LDepth > 0 then
            Dec(LDepth)
          else
            Exit;
        '[':
          Inc(LBrack);
        ']':
          if LBrack > 0 then
            Dec(LBrack);
        ',':
          if (LDepth = 0) and (LBrack = 0) then
            Inc(AParamIndex);
      end;
    end;
    Inc(LI);
  end;
  Result := True;
end;

function CollapseSpace(const S: string): string;
var
  LI: Integer;
  LC: AnsiChar;
  LSpace: Boolean;
begin
  Result := '';
  LSpace := False;
  for LI := 1 to System.Length(S) do
  begin
    LC := S[LI];
    if (LC = ' ') or (LC = #9) or (LC = #10) or (LC = #13) then
    begin
      if (Result <> '') and (not LSpace) then
      begin
        Result := Result + ' ';
        LSpace := True;
      end;
    end
    else
    begin
      Result := Result + LC;
      LSpace := False;
    end;
  end;
  if (Result <> '') and (Result[System.Length(Result)] = ' ') then
    System.SetLength(Result, System.Length(Result) - 1);
end;

function PrecedingKeyword(const ALowText: string; ANameStart: Integer): Boolean;
var
  LI, LEnd: Integer;
  LKw: string;
begin
  Result := False;
  LI := ANameStart - 1;
  while (LI >= 1) and ((ALowText[LI] = ' ') or (ALowText[LI] = #9) or
    (ALowText[LI] = #10) or (ALowText[LI] = #13)) do
    Dec(LI);
  LEnd := LI;
  while (LI >= 1) and EditorIdentChar(ALowText[LI]) do
    Dec(LI);
  if LEnd <= LI then
    Exit;
  LKw := System.Copy(ALowText, LI + 1, LEnd - LI);
  Result := (LKw = 'procedure') or (LKw = 'function') or
    (LKw = 'constructor') or (LKw = 'destructor') or (LKw = 'operator');
end;

function ParamsAt(const AText: string; AOpen: Integer): string;
var
  LI, LDepth: Integer;
  LState: (ssNormal, ssQuote, ssLine, ssBrace, ssParen);
  LC, LN: AnsiChar;
begin
  Result := '';
  if (AOpen < 1) or (AOpen > System.Length(AText)) or
    (AText[AOpen] <> '(') then
    Exit;
  LDepth := 0;
  LState := ssNormal;
  LI := AOpen + 1;
  while LI <= System.Length(AText) do
  begin
    LC := AText[LI];
    LN := #0;
    if LI < System.Length(AText) then
      LN := AText[LI + 1];
    case LState of
      ssQuote:
        if LC = '''' then
        begin
          if LN = '''' then
            Inc(LI)
          else
            LState := ssNormal;
        end;
      ssLine:
        if LC = #10 then
          LState := ssNormal;
      ssBrace:
        if LC = '}' then
          LState := ssNormal;
      ssParen:
        if (LC = '*') and (LN = ')') then
        begin
          LState := ssNormal;
          Inc(LI);
        end;
    else
      case LC of
        '''':
          LState := ssQuote;
        '{':
          LState := ssBrace;
        '/':
          if LN = '/' then
          begin
            LState := ssLine;
            Inc(LI);
          end;
        '(':
          if LN = '*' then
          begin
            LState := ssParen;
            Inc(LI);
          end
          else
          begin
            Inc(LDepth);
            Result := Result + LC;
          end;
        ')':
          if LDepth = 0 then
            Exit(CollapseSpace(Result))
          else
          begin
            Dec(LDepth);
            Result := Result + LC;
          end;
      else
        Result := Result + LC;
      end;
    end;
    Inc(LI);
  end;
  Result := '';
end;

function EditorSignatureParams(const AText: string; const AName: string): string;
var
  LLow, LNeedle: string;
  LPos, LA, LB, LOpen: Integer;
  LCand: string;
begin
  Result := '';
  if (AName = '') or (AText = '') then
    Exit;
  LLow := nextpas.core.text.ascii.LowerCase(AText);
  LNeedle := nextpas.core.text.ascii.LowerCase(AName);
  LCand := '';
  LPos := 1;
  while LPos <= System.Length(LLow) do
  begin
    LPos := nextpas.core.text.ascii.PosEx(LNeedle, LLow, LPos);
    if LPos <= 0 then
      Break;
    LA := LPos;
    LB := LPos + System.Length(LNeedle) - 1;
    if ((LA = 1) or (not EditorIdentChar(LLow[LA - 1]))) and
      ((LB >= System.Length(LLow)) or (not EditorIdentChar(LLow[LB + 1]))) and
      PrecedingKeyword(LLow, LA) then
    begin
      LOpen := LB + 1;
      while (LOpen <= System.Length(AText)) and
        ((AText[LOpen] = ' ') or (AText[LOpen] = #9)) do
        Inc(LOpen);
      if (LOpen <= System.Length(AText)) and (AText[LOpen] = '(') then
      begin
        LCand := ParamsAt(AText, LOpen);
        if LCand <> '' then
          Exit(LCand);
      end;
    end;
    Inc(LPos, System.Length(LNeedle));
    if LPos <= 0 then
      Break;
  end;
  Result := LCand;
end;

function DeclParamCount(const AParams: string): Integer;
var
  LI, LDepth, LBrack, LNames: Integer;
  LColon, LNonSpace: Boolean;
  LState: (ssNormal, ssQuote, ssLine, ssBrace, ssParen);
  LC, LN: AnsiChar;
begin
  Result := 0;
  if AParams = '' then
    Exit;
  LDepth := 0;
  LBrack := 0;
  LNames := 1;
  LColon := False;
  LNonSpace := False;
  LState := ssNormal;
  LI := 1;
  while LI <= System.Length(AParams) do
  begin
    LC := AParams[LI];
    LN := #0;
    if LI < System.Length(AParams) then
      LN := AParams[LI + 1];
    case LState of
      ssQuote:
        if LC = '''' then
        begin
          if LN = '''' then
            Inc(LI)
          else
            LState := ssNormal;
        end;
      ssLine:
        if LC = #10 then
          LState := ssNormal;
      ssBrace:
        if LC = '}' then
          LState := ssNormal;
      ssParen:
        if (LC = '*') and (LN = ')') then
        begin
          LState := ssNormal;
          Inc(LI);
        end;
    else
      case LC of
        '''':
          LState := ssQuote;
        '{':
          LState := ssBrace;
        '/':
          if LN = '/' then
          begin
            LState := ssLine;
            Inc(LI);
          end;
        '(':
          if LN = '*' then
          begin
            LState := ssParen;
            Inc(LI);
          end
          else
            Inc(LDepth);
        ')':
          if LDepth > 0 then
            Dec(LDepth);
        '[':
          Inc(LBrack);
        ']':
          if LBrack > 0 then
            Dec(LBrack);
        ':':
          if (LDepth = 0) and (LBrack = 0) then
            LColon := True;
        ',':
          if (LDepth = 0) and (LBrack = 0) and (not LColon) then
            Inc(LNames);
        ';':
          if (LDepth = 0) and (LBrack = 0) then
          begin
            if LNonSpace then
              Inc(Result, LNames);
            LNames := 1;
            LColon := False;
            LNonSpace := False;
          end;
      else
        if (LC <> ' ') and (LC <> #9) and (LC <> #10) and (LC <> #13) then
          LNonSpace := True;
      end;
    end;
    Inc(LI);
  end;
  if LNonSpace then
    Inc(Result, LNames);
end;

function EditorSignatureFormat(const AName, AParams: string;
  AParamIndex: Integer): string;
var
  LShow: string;
  LN: Integer;
begin
  LShow := AParams;
  if System.Length(LShow) > CODE888_TUI_EDIT_SIGNATURE_MAX then
  begin
    LShow := System.Copy(LShow, 1, CODE888_TUI_EDIT_SIGNATURE_MAX - 1) + '…';
  end;
  Result := AName + '(' + LShow + ')';
  { 声明形参个数：顶层 ';' 分组，每组 ':' 前的名字以 ',' 分隔。 }
  LN := DeclParamCount(AParams);
  if LN > 0 then
  begin
    if AParamIndex < 1 then
      AParamIndex := 1
    else if AParamIndex > LN then
      AParamIndex := LN;
    Result := Result + ' · ' + IntToStr(AParamIndex) + '/' + IntToStr(LN);
  end;
end;

initialization
  InitIdentTables;

end.
