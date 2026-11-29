unit code888.tui.editor.find;

{ E-EDITOR3 E3-T2 — 查找/替换纯判据（单源匹配器）。

  裁决（2026-10-21，见 docs/remediation.md E3-T2「匹配器单源裁决」）：
  - **匹配在 app 侧单源**：本单元是唯一匹配实现（literal 子串、ASCII 折叠、
    整词边界复用 `tui.lex.TuiLexIsIdentChar`）。core 侧只有命中**渲染 setter**
    `SetFindHits`，无匹配算法；且该 setter 只在 `IInputEditor.Render` 内生效，
    编辑页走行渲染服务、不经 core Render（core 侧无 `SetFindHits` 消费者可达），
    故不消费——理由与证据记入 CONTRACT §E1.6。
  - **大小写口径 = smart-case**：查询含 ASCII 大写即区分大小写，否则 ASCII 折叠
    （非 ASCII 字节逐字节比较，不做 Unicode 大小写折叠——UTF-8 折叠需 core 面，
    本卡不做）。
  - **命中不重叠**：左到右扫描，命中后跳过该命中长度（与 core `SetFindHits`
    区间语义一致：区间半开 [Start, Start+Len)）。
  - **上限**：命中集按 `CODE888_TUI_FIND_MAX_HITS` 截断（防无选择性查询爆内存 /
    帧预算；界面显示真实前 N 条并标注截断）。

  纯函数、零 I/O、零全局状态：单测直接驱动，编辑页与探针共用同一实现。 }

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.text.width,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.text.unicode.casefold,
  nextpas.core.regex,
  nextpas.core.regex.base,
  code888.tui.editor.doc,
  code888.tui.lex;

type
  { T4.1：append-only 扩展（旧集合值零变）。effRegex = 正则（core TRegex）；
    effUnicodeFold = Unicode full casefold（带折叠串→原文字节偏移映射）。
    regex 优先于 fold，二者不叠。 }
  TEditorFindFlag = (effCaseSensitive, effWholeWord, effRegex, effUnicodeFold);
  TEditorFindFlags = set of TEditorFindFlag;

  { 命中区间：UTF-8 字节偏移（0-based 半开 [Start, Start+Len)）。 }
  TEditorFindHit = record
    Start, Len: Integer;
  end;
  TEditorFindHits = array of TEditorFindHit;
  PEditorFindHit = ^TEditorFindHit;

const
  { 命中集上限（版本单源）：超出即截断，界面按真实计数显示前 N 条。 }
  CODE888_TUI_FIND_MAX_HITS = 10000;

{ smart-case 口径：查询含 ASCII 大写 → effCaseSensitive；AWholeWord → 整词。 }
function EditorFindFlagsOf(const AQuery: string; AWholeWord: Boolean): TEditorFindFlags;

{ T4.1：栏标志 → 匹配器 flags 装配单源（regex 优先，不叠 fold）。
  AExplicitCase=True 覆盖 smart-case 恒区分大小写。 }
function EditorFindFlagsOfEx(const AQuery: string; AWholeWord, ARegex,
  AUnicodeFold, AExplicitCase: Boolean): TEditorFindFlags;

{ T4.1：正则编译预检（fail-soft 判据单源）。非 regex 模式/空查询恒 True；
  core TRegex.TryCompile 失败 → AError 编译错误、Result=False，调用方清空
  命中集并显示 note（不抛、不静默、不写 buffer）。 }
function EditorFindTryCompile(const AQuery: string; AFlags: TEditorFindFlags;
  out AError: string): Boolean;

{ 全量匹配（单源）。空查询 → 空命中集。 }
function EditorFindAll(const AText, AQuery: string;
  AFlags: TEditorFindFlags): TEditorFindHits;

{ 全量匹配 + 截断位：ATruncated=True 表示命中超过
  CODE888_TUI_FIND_MAX_HITS 被截断（恰好等于上限时仍为 False）。 }
function EditorFindAllEx(const AText, AQuery: string;
  AFlags: TEditorFindFlags; out ATruncated: Boolean): TEditorFindHits;


{ T2.6：编辑跨度 → 命中集增量。AWindowText = 新文在
  [AWindowStart, AWindowStart+Length) 的切片（调用方按查询长向编辑点两侧
  扩边）；函数只在该窗口重匹配，保留编辑点前未受影响命中、把编辑点后的
  命中平移 Delta，并按左到右不重叠规则合并。返回 False = 需要调用方回退
  全量 FindRefresh（旧命中已截断/窗口截断/结果超上限）。 }
function EditorFindApplySpan(const AOldHits: TEditorFindHits;
  const AWindowText, AQuery: string; AFlags: TEditorFindFlags;
  AWindowStart, ANewLen, AEditStart, ARemoved, AInserted: Integer;
  out ANewHits: TEditorFindHits; out ATruncated: Boolean): Boolean;
{ 全部替换：一次成文（单次分配 + 单遍填充），ACount 返回替换处数。
  与 EditorFindAll 同口径（禁第二套匹配）。 }
function EditorReplaceAll(const AText, AQuery, AWithText: string;
  AFlags: TEditorFindFlags; out ACount: Integer): string;

{ 已知命中集 → 一次成文（单遍填充，不重跑匹配器）：调用方持有 AText 当前
  快照的命中集时用此入口（查找态不变量），与 EditorReplaceAll 同口径。 }
function EditorReplaceHits(const AText, AWithText: string;
  const AHits: TEditorFindHits): string;

{ 首个「可能与 [AOffset, +∞) 相交」的命中下标：命中按 Start 升序且不重叠，
  返回首个 Start+Len > AOffset 的下标；无则 Length(AHits)。二分 O(log n)。
  指针版供渲染面逐行取（页面持 `PEditorFindHit`，不复制命中集）。 }
function EditorFindFirstIntersect(const AHits: TEditorFindHits;
  AOffset: Integer): Integer;
function EditorFindFirstIntersectP(AP: PEditorFindHit; ACount,
  AOffset: Integer): Integer;

{ 首页点击/跳转：1-based 十进制行号解析（前后空白容忍；空/非法/0 → False）。 }
function EditorJumpLineOf(const AText: string; out ALine: Integer): Boolean;

{ 页脚栏文输入（单源格式面）：查找/替换两字段 + 命中计数 + 整词标；
  Field 0 = 查询、1 = 替换文（`▸` 标当前字段）；Width > 0 时按显示宽裁剪，
  截查询/替换段并保留右侧计数（`…` 收尾）。 }
type
  TEditorFindBarState = record
    Query, Replace: string;
    Hits, Cur: Integer;       { Cur = -1：无当前命中 }
    Field: Integer;
    ReplaceMode: Boolean;
    WholeWord: Boolean;
    Regex: Boolean;           { T4.1：正则模式标（栏文显示 `R `） }
    ExplicitCase: Boolean;    { T4.1：显式大小写标（栏文显示 `C `） }
    UnicodeFold: Boolean;     { T4.1：Unicode fold 标（栏文显示 `F `） }
    Truncated: Boolean;       { 命中集达上限（计数显示 `N+`） }
    Width: Integer;           { 0 = 不裁剪；>0 = 目标显示宽 }
  end;

function EditorFindBarText(const S: TEditorFindBarState): string;

implementation

const
  kAsciiUpperA = Ord('A');
  kAsciiUpperZ = Ord('Z');
  kAsciiLowerA = Ord('a');
  kAsciiFold = 32;

function AsciiLower(C: Byte): Byte; inline;
begin
  if (C >= kAsciiUpperA) and (C <= kAsciiUpperZ) then
    Result := C + kAsciiFold
  else
    Result := C;
end;

{ 单字节等值：ACaseFold 时 ASCII 折叠，否则逐字节。 }
function ByteEq(ACaseFold: Boolean; A, B: Byte): Boolean; inline;
begin
  if ACaseFold then
    Result := AsciiLower(A) = AsciiLower(B)
  else
    Result := A = B;
end;

function HasAsciiUpper(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to System.Length(S) do
    if (Byte(S[I]) >= kAsciiUpperA) and (Byte(S[I]) <= kAsciiUpperZ) then
      Exit(True);
  Result := False;
end;

function EditorFindFlagsOf(const AQuery: string; AWholeWord: Boolean): TEditorFindFlags;
begin
  Result := [];
  if HasAsciiUpper(AQuery) then
    Include(Result, effCaseSensitive);
  if AWholeWord then
    Include(Result, effWholeWord);
end;

function MatchAt(const AP: PAnsiChar; AIndex: Integer; const AQuery: string;
  ACaseFold: Boolean): Boolean;
var
  I: Integer;
begin
  for I := 1 to System.Length(AQuery) do
    if not ByteEq(ACaseFold, Byte(AP[AIndex + I - 1]), Byte(AQuery[I])) then
      Exit(False);
  Result := True;
end;

function WordBounded(const AP: PAnsiChar; ATextLen, AStart, ALen: Integer): Boolean;
begin
  if (AStart > 0) and TuiLexIsIdentChar(AnsiChar(AP[AStart - 1])) then
    Exit(False);
  if (AStart + ALen < ATextLen) and
    TuiLexIsIdentChar(AnsiChar(AP[AStart + ALen])) then
    Exit(False);
  Result := True;
end;

const
  kFoldQueryCap = 256;      { 栈上折叠查询上限；更长走通用回退（罕见） }

{ 通用回退：超长查询（> kFoldQueryCap）逐字节比较（不折叠栈表）。 }
function FindAllGeneric(const AText, AQuery: string; ACaseFold,
  AWholeWord: Boolean; out ATruncated: Boolean): TEditorFindHits;
var
  LTextLen, LQueryLen, LStart, LN, LCap: Integer;
  LP: PAnsiChar;
begin
  ATruncated := False;
  System.SetLength(Result, 0);
  LQueryLen := System.Length(AQuery);
  LTextLen := System.Length(AText);
  if (LQueryLen = 0) or (LTextLen < LQueryLen) then
    Exit;
  LP := PAnsiChar(AText);
  LCap := 0;
  LN := 0;
  LStart := 0;
  while LStart + LQueryLen <= LTextLen do
  begin
    if MatchAt(LP, LStart, AQuery, ACaseFold) and
      ((not AWholeWord) or WordBounded(LP, LTextLen, LStart, LQueryLen)) then
    begin
      if LN >= CODE888_TUI_FIND_MAX_HITS then
      begin
        ATruncated := True;
        Break;
      end;
      if LN >= LCap then
      begin
        if LCap = 0 then
          LCap := 64
        else
          LCap := LCap * 2;
        if LCap > CODE888_TUI_FIND_MAX_HITS then
          LCap := CODE888_TUI_FIND_MAX_HITS;
        System.SetLength(Result, LCap);
      end;
      Result[LN].Start := LStart;
      Result[LN].Len := LQueryLen;
      Inc(LN);
      Inc(LStart, LQueryLen);         { 不重叠：跳过整命中 }
    end
    else
      Inc(LStart);
  end;
  System.SetLength(Result, LN);
end;


{ ── T4.1 正则 / Unicode fold 匹配（单源：命中扫描仍只在本单元） ── }

type
  TFoldMapEntry = record
    OrigStart, OrigEnd: Integer;
  end;
  TFoldMap = array of TFoldMapEntry;

{ 逐码点折叠 AText → AFoldText 并建「折叠串字节 → 原文 UTF-8 字节起止」映射。
  full casefold 会改变字节长度（'ß' U+00DF → 'ss'、'İ' → 'i̇'），故折叠串
  每个字节都要记录其所属原文码点的整体区间；命中 [FStart,FStart+FLen) 经
  FoldLookup 反查原文 [OrigStart,OrigEnd)。ASCII/单字节折叠恒等，跳过 core。 }
procedure BuildFoldMap(const AText: string; out AFoldText: string;
  out AMap: TFoldMap);
var
  LI, LN, LFoldLen, LByteLen, LJ: Integer;
  LDec: TUTF8DecodeResult;
  LRawCp, LFold, LOut: string;
begin
  AFoldText := '';
  AMap := nil;
  LN := System.Length(AText);
  if LN = 0 then
    Exit;
  System.SetLength(LOut, LN + LN div 2 + 8);
  System.SetLength(AMap, System.Length(LOut));
  LFoldLen := 0;
  LI := 0;
  while LI < LN do
  begin
    LDec := UTF8Decode(PByte(@AText[LI + 1]), SizeUInt(LN - LI));
    if LDec.ByteLen <= 0 then
      LByteLen := 1
    else
      LByteLen := LDec.ByteLen;
    LRawCp := System.Copy(AText, LI + 1, LByteLen);
    if LByteLen = 1 then
    begin
      { ASCII/单字节：也要折叠大小写（S→s），不能原样保留；用本单元
        AsciiLower 单源，避免对每个 ASCII 字节走 core 全表 }
      System.SetLength(LFold, 1);
      LFold[1] := AnsiChar(AsciiLower(Byte(LRawCp[1])));
    end
    else
      LFold := UTF8CaseFold(LRawCp);
    if LFold = '' then
      LFold := LRawCp;
    while LFoldLen + System.Length(LFold) > System.Length(LOut) do
    begin
      System.SetLength(LOut, System.Length(LOut) * 2);
      System.SetLength(AMap, System.Length(LOut));
    end;
    for LJ := 1 to System.Length(LFold) do
    begin
      LOut[LFoldLen + LJ] := LFold[LJ];
      AMap[LFoldLen + LJ - 1].OrigStart := LI;
      AMap[LFoldLen + LJ - 1].OrigEnd := LI + LByteLen;
    end;
    Inc(LFoldLen, System.Length(LFold));
    Inc(LI, LByteLen);
  end;
  System.SetLength(LOut, LFoldLen);
  System.SetLength(AMap, LFoldLen);
  AFoldText := LOut;
end;

function FoldLookup(const AMap: TFoldMap; AStart, ALen: Integer;
  out OStart, OEnd: Integer): Boolean;
begin
  OStart := 0;
  OEnd := 0;
  Result := False;
  if (ALen <= 0) or (AStart < 0) or (AStart >= System.Length(AMap)) or
     (AStart + ALen - 1 >= System.Length(AMap)) then
    Exit;
  OStart := AMap[AStart].OrigStart;
  OEnd := AMap[AStart + ALen - 1].OrigEnd;
  Result := OEnd > OStart;
end;

{ 折叠串上跑字面量匹配（查询同折叠），命中反查原文偏移。与
  EditorFindAllEx 字面量快路径同口径：不重叠、整词、10000 帽。
  ACaseSensitive=True 时正文不折叠，退化为通用逐字节（ByteEq 同口径）。 }
function FindAllUnicodeFold(const AText, AQuery: string; AWholeWord,
  ACaseSensitive: Boolean; out ATruncated: Boolean): TEditorFindHits;
var
  LFoldText, LQ: string;
  LMap: TFoldMap;
  LFLen, LQLen, LPos, LLimit, LN, LLastEnd: Integer;
  OStart, OEnd: Integer;
  LP: PAnsiChar;
begin
  ATruncated := False;
  Result := nil;
  if (AQuery = '') or (AText = '') then
    Exit;
  if ACaseSensitive then
    Exit(FindAllGeneric(AText, AQuery, False, AWholeWord, ATruncated));
  BuildFoldMap(AText, LFoldText, LMap);
  LQ := UTF8CaseFold(AQuery);
  LFLen := System.Length(LFoldText);
  LQLen := System.Length(LQ);
  if (LQLen = 0) or (LFLen < LQLen) then
    Exit;
  LP := PAnsiChar(LFoldText);
  LLimit := LFLen - LQLen;
  LN := 0;
  LPos := 0;
  LLastEnd := 0;                     { 已收命中集的原文结束偏移（不重叠闸） }
  while LPos <= LLimit do
  begin
    if (LP[LPos] = LQ[1]) and
       (System.CompareByte(LP[LPos], PAnsiChar(LQ)^, SizeUInt(LQLen)) = 0) then
    begin
      if FoldLookup(LMap, LPos, LQLen, OStart, OEnd) and
        (OStart >= LLastEnd) and     { full fold 变长：不能按折叠串查询长跳，
                                       改用原文偏移闸保证不重叠 }
        ((not AWholeWord) or WordBounded(PAnsiChar(AText),
          System.Length(AText), OStart, OEnd - OStart)) then
      begin
        if LN >= CODE888_TUI_FIND_MAX_HITS then
        begin
          ATruncated := True;
          Break;
        end;
        if LN >= System.Length(Result) then
        begin
          if System.Length(Result) = 0 then
            System.SetLength(Result, 64)
          else
            System.SetLength(Result, System.Length(Result) * 2);
        end;
        Result[LN].Start := OStart;
        Result[LN].Len := OEnd - OStart;
        Inc(LN);
        LLastEnd := OEnd;
        { 逐折叠字节推进（不按 LQLen 跳）；同原文码点的多折叠字节会再命中，
          但 OStart>=LLastEnd 闸把它们挡下 }
        Inc(LPos);
        Continue;
      end;
    end;
    Inc(LPos);
  end;
  System.SetLength(Result, LN);
end;

{ 正则路径：core TRegex.FindAll 的 TMatch.Start/Len 是**原文 UTF-8 字节偏移**
  （PAnsiChar(AInput)+Length(AInput) 字节扫描），与 TEditorFindHit 同坐标系。
  必须传 CODE888_TUI_FIND_MAX_HITS+1 区分「恰好 10000」与「>10000」；
  过滤空匹配（Len=0）避免装饰/替换错位；不重叠由 core FindAll 自身保证。 }
function FindAllRegex(const AText, AQuery: string; AFlags: TEditorFindFlags;
  out ATruncated: Boolean): TEditorFindHits;
var
  LRegex: TRegex;
  LErr: string;
  LMatches: TMatchArray;
  LI, LN, LStart, LLen: Integer;
  LRFlags: TRegexFlags;
begin
  ATruncated := False;
  Result := nil;
  if (AQuery = '') or (AText = '') then
    Exit;
  if not TRegex.TryCompile(AQuery, LRegex, LErr) then
    Exit;                             { fail-soft：调用方预检，此处再守一次 }
  LRFlags := [];
  if not (effCaseSensitive in AFlags) then
    Include(LRFlags, rfCaseInsensitive);
  if LRFlags <> [] then
    LRegex := TRegex.Compile(AQuery, LRFlags)
  else
    LRegex := TRegex.Compile(AQuery);
  LMatches := LRegex.FindAll(AText, CODE888_TUI_FIND_MAX_HITS + 1);
  LRegex.Free;
  { 命中上限已知（10000）→ 一次预分配，避免 64→128→…→10000 的多次
    realloc+拷贝（1MiB/万命中实测省 ~8ms，见 R931 度量）。 }
  System.SetLength(Result, CODE888_TUI_FIND_MAX_HITS);
  LN := 0;
  for LI := 0 to System.Length(LMatches) - 1 do
  begin
    if LN >= CODE888_TUI_FIND_MAX_HITS then
    begin
      ATruncated := True;
      Break;
    end;
    LStart := Integer(LMatches[LI].Start);
    LLen := Integer(LMatches[LI].Len);
    if LLen <= 0 then
      Continue;                       { 空匹配跳过 }
    Result[LN].Start := LStart;
    Result[LN].Len := LLen;
    Inc(LN);
  end;
  System.SetLength(Result, LN);
end;

function EditorFindFlagsOfEx(const AQuery: string; AWholeWord, ARegex,
  AUnicodeFold, AExplicitCase: Boolean): TEditorFindFlags;
begin
  Result := [];
  if ARegex then
    Include(Result, effRegex)
  else if AUnicodeFold then
    Include(Result, effUnicodeFold);
  if AExplicitCase or HasAsciiUpper(AQuery) then
    Include(Result, effCaseSensitive);
  if AWholeWord then
    Include(Result, effWholeWord);
end;

function EditorFindTryCompile(const AQuery: string; AFlags: TEditorFindFlags;
  out AError: string): Boolean;
var
  LRegex: TRegex;
begin
  AError := '';
  if (not (effRegex in AFlags)) or (AQuery = '') then
    Exit(True);
  Result := TRegex.TryCompile(AQuery, LRegex, AError);
  if Result then
    LRegex.Free;
end;

function EditorFindApplySpan(const AOldHits: TEditorFindHits;
  const AWindowText, AQuery: string; AFlags: TEditorFindFlags;
  AWindowStart, ANewLen, AEditStart, ARemoved, AInserted: Integer;
  out ANewHits: TEditorFindHits; out ATruncated: Boolean): Boolean;
var
  LWinHits: TEditorFindHits;
  LWinTrunc: Boolean;
  LDelta, LEditEnd, LQueryLen, LRescanStart, LRescanEnd: Integer;
  LBeforeN, LAfterI, LOldN, LWinN, LI, LN, LCap, LLastEnd: Integer;
  LRescanEndOld: Integer;
  IB, IA, IW, LStartAbs, LCandStart, LCandLen, LBest, LBestSrc: Integer;
begin
  Result := False;
  ANewHits := nil;
  ATruncated := False;
  LQueryLen := System.Length(AQuery);
  if LQueryLen = 0 then
    Exit;
  LDelta := AInserted - ARemoved;
  LEditEnd := AEditStart + AInserted;
  LWinHits := EditorFindAllEx(AWindowText, AQuery, AFlags, LWinTrunc);
  if LWinTrunc then
    Exit;

  LOldN := System.Length(AOldHits);
  LWinN := System.Length(LWinHits);
  LRescanStart := AEditStart - LQueryLen;
  if LRescanStart < 0 then
    LRescanStart := 0;
  LRescanEnd := LEditEnd + LQueryLen;
  if LRescanEnd > ANewLen then
    LRescanEnd := ANewLen;
  LBeforeN := 0;
  while (LBeforeN < LOldN) and
    (AOldHits[LBeforeN].Start + AOldHits[LBeforeN].Len <= LRescanStart) do
    Inc(LBeforeN);
  { 审查（2026-11-30，editor 批次1 high）：**裁剪判据必须统一到旧文坐标**。
    旧实现把 `LRescanEnd`（**新文**坐标 = LEditEnd + LQueryLen）直接与
    `AOldHits[].Start`（**旧文**坐标）比较，而合并时同一批命中又按 `+LDelta`
    平移 ⇒ 插入 N 字节时，旧起点落在 [AEditStart, AEditStart+N+Q) 的命中
    被误判为「窗口内」而丢弃；它们平移后实际在 [AEditStart+N, AEditStart+2N+Q)，
    但调用方窗口只到 LStart + LInserted + 2*Q + 1 ⇒ **再也补不回来**。
    后果：高亮少一条、F3 跳过；`ReplaceAllOccurrences` 按这份命中集成文并返回
    `Length(FFindHits)` 当「已替换 N 处」⇒ **批量替换静默漏改**。
    修法：编辑点之后（旧坐标 >= AEditStart + ARemoved）的命中，其**平移后**
    位置必须仍在重扫窗内才丢；等价判据是旧坐标 `< AEditStart + ARemoved + LQueryLen`。
    （`AEditStart + ARemoved + LQueryLen` 与旧实现的 `LRescanEnd` 在 N=1 时
    恰好相等，所以既有单字节门测抓不到。） }
  { 两条判据都要保留（它们覆盖不同情形）：
    ① `AOldHits[].Start < AEditStart + ARemoved` —— 命中**落在编辑区**内（旧坐标）；
    ② `AOldHits[].Start + LDelta < LRescanEnd` —— 命中**平移后**仍在重扫窗内
       （新坐标）。② 用平移后的位置比，才是同一坐标系。
    旧实现把 ② 写成 `AOldHits[].Start < LRescanEnd`（漏了 +LDelta），
    在 N=1 时恰好等价，所以既有门测抓不到。 }
  { 统一到**旧文**坐标比较：
    ① 落在编辑区内：`Start < AEditStart + ARemoved`（本就是旧坐标）；
    ② 平移后仍落在重扫窗内：把新坐标右界 `LRescanEnd` 反推回旧坐标
       （`- LDelta`），即 `Start < LRescanEnd - LDelta`。
    旧实现 ② 写成 `Start < LRescanEnd`（漏了 `- LDelta`）⇒ 插入 N 字节时
    右界被高估 N，把平移后已出窗的命中当成「窗内」丢弃，且再也补不回来。 }
  { 审查（2026-11-30，editor 批次1 high）：**裁剪判据必须统一坐标系**。
    旧实现把新坐标右界 `LRescanEnd`（= LEditEnd + Q）直接与旧坐标
    `AOldHits[].Start` 比较。这在 `LDelta <= 0`（删除/等长替换）时恰好安全，
    但**插入 N>1 字节时会高估右界 N**：旧起点落在
    [AEditStart+ARemoved, AEditStart+ARemoved+N+Q) 的命中被误判为「仍在窗内」
    而丢弃，它们平移后实际在 [AEditStart+N, AEditStart+2N+Q)，而调用方窗口
    只到 `LStart + LInserted + 2*Q + 1` ⇒ **再也补不回来**。
    后果：高亮少一条、F3 跳过；`ReplaceAllOccurrences` 按这份命中集成文并返回
    `Length(FFindHits)` 当「已替换 N 处」⇒ **批量替换静默漏改**。
    既有门 `TestFindSpanNewHitFromInsert` 只插单字节（N=1 时 `LDelta=1`，
    偏差恰好为 0，缺陷不可见）。
    修法：把新坐标右界**反推回旧坐标**再比较 —— 旧坐标下的窗右界是
    `LRescanEnd - LDelta`。`LDelta <= 0` 时该式 >= LRescanEnd，即比旧实现更宽，
    不会误丢（delete 语义保持不变）；`LDelta > 0` 时才收紧到正确位置。 }
  { 旧坐标下的重扫窗右界：
    · LDelta <= 0（删除/等长）：窗右界 = LRescanEnd（旧实现原样，delete 语义不变）；
    · LDelta >  0（插入）：必须扣掉 LDelta，否则高估 N 字节，
      把平移后已出窗的命中误留成「窗内」而丢弃，且再也补不回来。 }
  if LDelta > 0 then
    LRescanEndOld := LRescanEnd - LDelta
  else
    LRescanEndOld := LRescanEnd;
  LAfterI := LBeforeN;
  while (LAfterI < LOldN) and
    ((AOldHits[LAfterI].Start < LRescanEndOld) or
     (AOldHits[LAfterI].Start < AEditStart + ARemoved)) do
    Inc(LAfterI);

  LCap := LBeforeN + (LOldN - LAfterI) + LWinN;
  if LCap > CODE888_TUI_FIND_MAX_HITS then
    Exit;
  if LCap = 0 then
  begin
    Result := True;
    Exit;
  end;
  System.SetLength(ANewHits, LCap);

  IB := 0;
  IA := LAfterI;
  IW := 0;
  LN := 0;
  LLastEnd := 0;
  while (IB < LBeforeN) or (IA < LOldN) or (IW < LWinN) do
  begin
    { 窗口命中只留与编辑区相交者；右界 +LDelta 补回被丢旧命中的平移版（L2#22）。 }
    while IW < LWinN do
    begin
      LStartAbs := AWindowStart + LWinHits[IW].Start;
      if (LStartAbs + LWinHits[IW].Len > LRescanStart) and
        (LStartAbs < LRescanEnd + LDelta) then
        Break;
      Inc(IW);
    end;
    LBest := High(Integer);
    LBestSrc := 0;
    if IB < LBeforeN then
    begin
      LBest := AOldHits[IB].Start;
      LBestSrc := 1;
    end;
    if IA < LOldN then
    begin
      LCandStart := AOldHits[IA].Start + LDelta;
      if LCandStart < LBest then
      begin
        LBest := LCandStart;
        LBestSrc := 2;
      end;
    end;
    if IW < LWinN then
    begin
      LCandStart := AWindowStart + LWinHits[IW].Start;
      if LCandStart < LBest then
      begin
        LBest := LCandStart;
        LBestSrc := 3;
      end;
    end;
    if LBestSrc = 1 then
    begin
      LCandStart := AOldHits[IB].Start;
      LCandLen := AOldHits[IB].Len;
      Inc(IB);
    end
    else if LBestSrc = 2 then
    begin
      LCandStart := AOldHits[IA].Start + LDelta;
      LCandLen := AOldHits[IA].Len;
      Inc(IA);
    end
    else
    begin
      LCandStart := AWindowStart + LWinHits[IW].Start;
      LCandLen := LWinHits[IW].Len;
      Inc(IW);
    end;
    if LCandStart < LLastEnd then
      Continue;                        { 合并后仍保持左到右不重叠 }
    ANewHits[LN].Start := LCandStart;
    ANewHits[LN].Len := LCandLen;
    Inc(LN);
    LLastEnd := LCandStart + LCandLen;
  end;
  System.SetLength(ANewHits, LN);
  Result := True;
end;

{ 单源匹配（热路径）：查询折叠进栈表 + 首字节快筛 + 命中后整段跳过。
  O(n) 单遍、无逐位置函数调用；命中集按倍增扩容（上限即停）。 }
function EditorFindAll(const AText, AQuery: string;
  AFlags: TEditorFindFlags): TEditorFindHits;
var
  LTruncated: Boolean;
begin
  Result := EditorFindAllEx(AText, AQuery, AFlags, LTruncated);
end;

function EditorFindAllEx(const AText, AQuery: string;
  AFlags: TEditorFindFlags; out ATruncated: Boolean): TEditorFindHits;
var
  LCaseFold, LWholeWord: Boolean;
  LTextLen, LQueryLen, LPos, LLimit, LN, LCap, LJ, LI: Integer;
  LP: PAnsiChar;
  LQ: array[0..kFoldQueryCap - 1] of Byte;
  LMap: array[0..255] of Byte;
begin
  ATruncated := False;
  System.SetLength(Result, 0);
  LQueryLen := System.Length(AQuery);
  LTextLen := System.Length(AText);
  if (LQueryLen = 0) or (LTextLen = 0) then
    Exit;
  { T4.1 三路径分派（匹配器接口不变）：regex 优先；Unicode fold 次之；
    其余保留既有 ASCII 字面量快路径（1MiB 门零回归）。 }
  if effRegex in AFlags then
    Exit(FindAllRegex(AText, AQuery, AFlags, ATruncated));
  if effUnicodeFold in AFlags then
    Exit(FindAllUnicodeFold(AText, AQuery, effWholeWord in AFlags,
      effCaseSensitive in AFlags, ATruncated));
  if LTextLen < LQueryLen then
    Exit;
  LCaseFold := not (effCaseSensitive in AFlags);
  LWholeWord := effWholeWord in AFlags;
  if LQueryLen > kFoldQueryCap then
    Exit(FindAllGeneric(AText, AQuery, LCaseFold, LWholeWord, ATruncated));
  if LCaseFold then
    for LI := 0 to 255 do
      if (LI >= kAsciiUpperA) and (LI <= kAsciiUpperZ) then
        LMap[LI] := Byte(LI + kAsciiFold)
      else
        LMap[LI] := Byte(LI);
  for LJ := 0 to LQueryLen - 1 do
    if LCaseFold then
      LQ[LJ] := LMap[Byte(AQuery[LJ + 1])]
    else
      LQ[LJ] := Byte(AQuery[LJ + 1]);
  LP := PAnsiChar(AText);
  LLimit := LTextLen - LQueryLen;      { 末个可起始位置（含） }
  LCap := 0;
  LN := 0;
  LPos := 0;
  { 两条专用内环：折叠/精确各一条——循环不变量不进逐字节分支（热路径）。 }
  if LCaseFold then
  begin
    while LPos <= LLimit do
    begin
      if LMap[Byte(LP[LPos])] <> LQ[0] then
      begin
        Inc(LPos);
        Continue;
      end;
      LJ := 1;
      while (LJ < LQueryLen) and (LMap[Byte(LP[LPos + LJ])] = LQ[LJ]) do
        Inc(LJ);
      if (LJ = LQueryLen) and
        ((not LWholeWord) or WordBounded(LP, LTextLen, LPos, LQueryLen)) then
      begin
        if LN >= CODE888_TUI_FIND_MAX_HITS then
        begin
          ATruncated := True;
          Break;
        end;
        if LN >= LCap then
        begin
          if LCap = 0 then
            LCap := 64
          else
            LCap := LCap * 2;
          if LCap > CODE888_TUI_FIND_MAX_HITS then
            LCap := CODE888_TUI_FIND_MAX_HITS;
          System.SetLength(Result, LCap);
        end;
        Result[LN].Start := LPos;
        Result[LN].Len := LQueryLen;
        Inc(LN);
        Inc(LPos, LQueryLen);          { 不重叠：跳过整命中 }
      end
      else
        Inc(LPos);
    end;
  end
  else
  begin
    while LPos <= LLimit do
    begin
      if Byte(LP[LPos]) <> LQ[0] then
      begin
        Inc(LPos);
        Continue;
      end;
      LJ := 1;
      while (LJ < LQueryLen) and (Byte(LP[LPos + LJ]) = LQ[LJ]) do
        Inc(LJ);
      if (LJ = LQueryLen) and
        ((not LWholeWord) or WordBounded(LP, LTextLen, LPos, LQueryLen)) then
      begin
        if LN >= CODE888_TUI_FIND_MAX_HITS then
        begin
          ATruncated := True;
          Break;
        end;
        if LN >= LCap then
        begin
          if LCap = 0 then
            LCap := 64
          else
            LCap := LCap * 2;
          if LCap > CODE888_TUI_FIND_MAX_HITS then
            LCap := CODE888_TUI_FIND_MAX_HITS;
          System.SetLength(Result, LCap);
        end;
        Result[LN].Start := LPos;
        Result[LN].Len := LQueryLen;
        Inc(LN);
        Inc(LPos, LQueryLen);          { 不重叠：跳过整命中 }
      end
      else
        Inc(LPos);
    end;
  end;
  System.SetLength(Result, LN);
end;

{ 已知命中集 → 一次成文（单遍填充，不重跑匹配器）：调用方保证 AHits 是
  AText 快照的命中（`editor` 查找态的不变量）。与 EditorReplaceAll 同口径。 }
function EditorReplaceHits(const AText, AWithText: string;
  const AHits: TEditorFindHits): string;
var
  I, LPos, LNewLen, LOut: Integer;
begin
  if System.Length(AHits) = 0 then
    Exit(AText);
  LNewLen := System.Length(AText);
  for I := 0 to System.Length(AHits) - 1 do
    Inc(LNewLen, System.Length(AWithText) - AHits[I].Len);
  System.SetLength(Result, LNewLen);
  LPos := 0;
  LOut := 1;
  for I := 0 to System.Length(AHits) - 1 do
  begin
    if AHits[I].Start > LPos then
    begin
      System.Move(AText[LPos + 1], Result[LOut], AHits[I].Start - LPos);
      Inc(LOut, AHits[I].Start - LPos);
    end;
    if System.Length(AWithText) > 0 then
    begin
      System.Move(AWithText[1], Result[LOut], System.Length(AWithText));
      Inc(LOut, System.Length(AWithText));
    end;
    LPos := AHits[I].Start + AHits[I].Len;
  end;
  if LPos < System.Length(AText) then
    System.Move(AText[LPos + 1], Result[LOut], System.Length(AText) - LPos);
end;

function EditorReplaceAll(const AText, AQuery, AWithText: string;
  AFlags: TEditorFindFlags; out ACount: Integer): string;
var
  LHits: TEditorFindHits;
begin
  LHits := EditorFindAll(AText, AQuery, AFlags);
  ACount := System.Length(LHits);
  Result := EditorReplaceHits(AText, AWithText, LHits);
end;

function EditorFindFirstIntersectP(AP: PEditorFindHit; ACount,
  AOffset: Integer): Integer;
var
  LLo, LHi, LMid: Integer;
  LHit: PEditorFindHit;
begin
  LLo := 0;
  LHi := ACount;
  while LLo < LHi do
  begin
    LMid := (LLo + LHi) div 2;
    LHit := AP + LMid;
    if LHit^.Start + LHit^.Len > AOffset then
      LHi := LMid
    else
      LLo := LMid + 1;
  end;
  Result := LLo;
end;

function EditorFindFirstIntersect(const AHits: TEditorFindHits;
  AOffset: Integer): Integer;
begin
  if System.Length(AHits) = 0 then
    Exit(0);
  Result := EditorFindFirstIntersectP(@AHits[0], System.Length(AHits), AOffset);
end;

function EditorJumpLineOf(const AText: string; out ALine: Integer): Boolean;
var
  I, LFrom, LTo, LDigits: Integer;
  LAcc: Int64;
begin
  ALine := 0;
  LFrom := 1;
  LTo := System.Length(AText);
  while (LFrom <= LTo) and (AText[LFrom] = ' ') do
    Inc(LFrom);
  while (LTo >= LFrom) and (AText[LTo] = ' ') do
    Dec(LTo);
  if LFrom > LTo then
    Exit(False);
  LAcc := 0;
  LDigits := 0;
  for I := LFrom to LTo do
  begin
    if (AText[I] < '0') or (AText[I] > '9') then
      Exit(False);
    LAcc := LAcc * 10 + (Ord(AText[I]) - Ord('0'));
    Inc(LDigits);
    if (LDigits > 7) or (LAcc > High(Integer)) then
      Exit(False);
  end;
  if LAcc < 1 then
    Exit(False);
  ALine := Integer(LAcc);
  Result := True;
end;

{ 十进制（core 门面 IntToStr：本单元零 RTL；栏文非热路径，可分配）。 }
function BarIntStr(AValue: Integer): string;
begin
  Result := IntToStr(AValue);
end;

function EditorFindBarText(const S: TEditorFindBarState): string;
var
  LHead, LMid, LTail: string;
  LAvail: Integer;
begin
  if S.ReplaceMode then
  begin
    if S.Field = 1 then
    begin
      LHead := S.Query + '→▸';
      LMid := S.Replace;
    end
    else
    begin
      LHead := '▸';
      LMid := S.Query + '→' + S.Replace;
    end;
  end
  else
  begin
    LHead := '▸';
    LMid := S.Query;
  end;
  LTail := '';
  if S.Query <> '' then
  begin
    if S.Truncated then
    begin
      { 截断标只跟总数（当前下标仍是真实前 N 条内） }
      if S.Hits > 0 then
        LTail := BarIntStr(S.Hits) + '+'
      else
        LTail := '0';
    end
    else if S.Hits > 0 then
      LTail := BarIntStr(S.Hits)
    else
      LTail := '0';
    if S.Cur >= 0 then
      LTail := BarIntStr(S.Cur + 1) + '/' + LTail
    else
      LTail := '0/' + LTail;
    if S.WholeWord then
      LTail := 'W ' + LTail;
    if S.Regex then
      LTail := 'R ' + LTail;
    if S.ExplicitCase then
      LTail := 'C ' + LTail;
    if S.UnicodeFold then
      LTail := 'F ' + LTail;
    LTail := '  ' + LTail;
  end;
  Result := LHead + LMid + LTail;
  if (S.Width > 0) and (Integer(StringDisplayWidth(Result)) > S.Width) then
  begin
    LAvail := S.Width - Integer(StringDisplayWidth(LHead)) -
      Integer(StringDisplayWidth(LTail)) - 1;
    if LAvail < 0 then
      LAvail := 0;
    Result := LHead + TruncateToWidth(LMid, LAvail) + '…' + LTail;
  end;
end;

end.
