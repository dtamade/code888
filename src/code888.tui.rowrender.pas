unit code888.tui.rowrender;

{**
 * E3-T3 单源行渲染服务（冻结接口见 docs/tui/CONTRACT.md §49）。
 *
 * 四件能力：
 *   ① 零拷贝行视图 `TTuiRowView`（P/Len + token/选区借用视图，不拥有）；
 *   ② 行缓存：键 = 全部渲染输入（内容哈希/长度/选区哈希/光标字节/源域+源
 *      标识/语言/语法世代/基底样式+调色板哈希/行号+原点+宽度+填充位）；
 *      键全等且缓冲回读抽检一致才命中——命中不触缓冲、不取 token、不算列映射；
 *   ③ token 池：`TTuiTokensInto` 单源供词，逐行槽位缓冲复用（稳态零堆分配），
 *      键 =（内容哈希, 长度, 语言, 语法世代, 源域, 源标识）；
 *   ④ 列映射窗口：`AWidth > 0` 时只扫到可见列右缘（不可见后缀不付费）；
 *      `AWidth <= 0` 与旧 `RenderRow` 逐字节等价（等价安全网腿钉死）。
 *
 * 附：软换行断点纯算法（E3-T6）`TuiWrapBreaks` 与段区间/段号查询——
 * 按显示列宽求段起点，断点只落字素边界，复用调用方容量（稳态零分配）。
 *
 * 计数：`TTuiRowCounters` 四计数（纯整数，无分配）。单线程使用（TUI 线程）；
 * 一页一实例，跨页禁共享别名（缓冲回读兜底跨页覆写）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  nextpas.core.tui.modifier,
  nextpas.core.checksum.fnv64,
  code888.version,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.theme;

type
  { 选区区间（布局同 TScrollbackSelRun；行视图借用，不拥有） }
  TTuiSelRun = record
    ColFrom, ColTo: Integer;
  end;
  PTuiSelRun = ^TTuiSelRun;

  { 列映射复用池（列 → 显示列；同旧 TColMapArray 语义） }
  TColMapArray = array of Integer;

  { 软换行段起点（字节偏移，升序；[0] 恒 0）。core 未经现有 uses 暴露
    TIntArray，故本单元自持同形类型，避免新增加单元依赖。 }
  TTuiWrapBreaks = array of Integer;

  TTuiRowSource = (rsEditor, rsScrollback);

  { 零拷贝行视图：所有指针/数组均为**借用**，调用期内有效 }
  TTuiRowView = record
    P: PAnsiChar;
    Len: Integer;
    Tokens: PTuiTokenSpan;
    TokCount: Integer;
    SelRuns: PTuiSelRun;
    SelCount: Integer;
    SelHash: QWord;        { 0 = 服务按 SelRuns 现算 }
    Source: TTuiRowSource;
    SourceTag: Int64;      { 文件世代 / 模型世代 }
    Lang: TLangId;
    TokGen: Int64;         { 语法世代（编辑面 = 前沿+1；未升级 = 0） }
    TokId: Int64;          { token 池行身份（0 = 无身份，退化为内容键） }
    CaretByte: Integer;    { -1 = 本行无光标 }
  end;

  { 单源供词面：写满 ACap 前缀，报真实总数（可 > ACap → 调用方扩容重取） }
  TTuiTokensInto = procedure(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
    AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer;
    out ANeeded: Integer) of object;

  TTuiRowCounters = record
    TokCalls: Int64;       { 供词调用（token 池未命中） }
    TokHits: Int64;        { token 池命中（热路径零供词） }
    RowHits: Int64;        { 行缓存命中（键全等 + 回读一致；不触缓冲） }
    RowMiss: Int64;        { 行缓存未命中/回读不一致（重写） }
  end;

{ 选区区间哈希（FNV-1a 64，零堆分配；空 = 偏移值，与 core 空输入同义） }
function TuiSelRunsHash(ARuns: PTuiSelRun; ACount: Integer): QWord;

{ 反色：交换前景/背景 }
function TuiRowInvertStyle(const A: TStyle): TStyle;

{ 行身份键（token 池）：块/行/段 或 编辑行号 → 稳定 64 位标识。
  ABlock < 0（纯视图行）或无身份调用返回 0（池退化为内容键）。 }
function TuiRowTokId(ABlock, ALine, ASeg: Integer): Int64;

{ 建列映射（窗口面）：写 AColMap[0..AScanned]，返回已扫显示宽（不含未扫后缀）。
  AWidth > 0 时扫到覆盖 AWidth 列即停；AWidth <= 0 扫全行。 }
function TuiRowMap(AP: PAnsiChar; ALen, AWidth: Integer;
  var AColMap: TColMapArray; out AScanned: Integer): Integer;

{ 软换行断点纯算法（E3-T6）：按显示列宽 ACols 求各段起始字节偏移。
  返回段数（≥1；空行 = 1 段）；ABreaks[0] = 0、升序、长度 ≥ 返回值。
  断点只落字素边界（与 `TuiRowMap` 同走 `RowDisplayStep`，tab 记
  CODE888_TUI_TAB_WIDTH 列）；单字素本身宽于 ACols 时独占一段（不产空段）；
  ACols <= 0 → 单段。复用 ABreaks 既有容量，仅在容量不足时 SetLength。 }
function TuiWrapBreaks(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks: TTuiWrapBreaks): Integer;

{ 取第 ASeg 段字节区间 [AStartByte, AEndByte)：段 i 终点 = 段 i+1 起点，
  末段终点 = ALen；ASeg 越界 → [ALen, ALen)（空段）。 }
procedure TuiWrapSegment(const ABreaks: TTuiWrapBreaks; ASegCount,
  ALen, ASeg: Integer; out AStartByte, AEndByte: Integer);

{ 字节偏移 → 段号（二分查找；结果夹紧到 [0, ASegCount-1]）。 }
function TuiWrapSegOf(const ABreaks: TTuiWrapBreaks; ASegCount,
  AByte: Integer): Integer;

{ 单行写入（整行 / 窗口）：token 分色 + 选区反色；AFill = 先以 ABase 填满行
  （编辑页背景）；AWidth <= 0 = 整行映射（与旧 RenderRow 等价）。 }
procedure TuiRowWrite(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  var AColMap: TColMapArray; AFill: Boolean);

type
  TRowRenderService = class
  private
    type
      TRowSlot = record
        HasKey: Boolean;
        Key: QWord;
        ColValid: Boolean;
        ColKey: QWord;
        ColScanned: Integer;
        ColWidth: Integer;
        ColMap: TColMapArray;
        ProbeCount: Integer;
        ProbeX: array[0..7] of Integer;
        ProbeCell: array[0..7] of TCell;
      end;
      PRowSlot = ^TRowSlot;
      { token 池条目（键 = 行身份 + 内容 + 语言 + 语法世代）：集内路槽复用，
        命中零供词、零分配；逐出行身份换入旧行身份即换出（O(1) 定路）。 }
      TTokEntry = record
        Key: QWord;
        Count: Integer;
        Tokens: array of TTuiTokenSpan;
      end;
  const
    { 每集路数：集数 = CODE888_TUI_ROWTOKEN_CACHE_CAP（总入口 = CAP × 路数）。
      路数 ≥ 4 时，「可见行数 ≤ 集数」的滚动回看必然零供词（G11 口径）。 }
    kTokWays = 8;
  private
    FRows: array of TRowSlot;
    FCap: Integer;
    FTok: array of TTokEntry;
    FTokSets: Integer;
    FVictim: array of Byte;
    FTokens: TTuiTokensInto;
    FCounters: TTuiRowCounters;
    function SlotOf(ARow: Integer): PRowSlot;
    function TokensFor(const ALine: TTuiRowView; ALen: Integer;
      AHash: QWord; out ACount: Integer): PTuiTokenSpan;
    procedure EnsureColMap(ASlot: PRowSlot; const ALine: TTuiRowView;
      ALen, AWidth: Integer; AHash: QWord);
    procedure CaptureProbes(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      ALen: Integer; AFill: Boolean; ASlot: PRowSlot);
    function ProbesMatch(ABuf: TBuffer; ARow: Integer;
      ASlot: PRowSlot): Boolean;
    procedure WriteCore(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      const ALine: TTuiRowView; ATokens: PTuiTokenSpan; ATokCount: Integer;
      ABase: TStyle; const APalette: array of TTuiSyntaxStyle;
      var AColMap: TColMapArray; AScanned, AMapWidth: Integer; AFill: Boolean);
  public
    constructor Create(ATokens: TTuiTokensInto);
    destructor Destroy; override;
    { True = 命中（不触缓冲）；False = 重写（ASkipReadback=True 时信任键，
      不做回读校验——仅限调用方自证缓冲未变的场景）。 }
    function RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      const ALine: TTuiRowView; ABase: TStyle;
      const APalette: array of TTuiSyntaxStyle; AFill: Boolean;
      ASkipReadback: Boolean = False): Boolean;
    procedure Invalidate(ARow: Integer);
    procedure InvalidateAll;
    function Counters: TTuiRowCounters;
    property TokensInto: TTuiTokensInto read FTokens;
  end;

implementation

const
  { 字素吸附游标上限（无；仅常量表达「无上限」语义由 LLen 钳制） }
  kProbeMax = 8;
  { 行清底空格块：`FillH(' ')` 每格走字素解码，冷开 47×200 格实测 ~1.0ms；
    定长 ASCII 块经 SetStringP 的 ASCII 快道一次写入，等价语义（宽字残留由
    TextSpanWriteRow 的 Prepare 清理），且不分配。 }
  kSpaceChunk = 256;

var
  GSpaces: array[0..kSpaceChunk - 1] of AnsiChar;

procedure FillRowSpaces(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ABase: TStyle);
var
  LDone, LChunk: Integer;
begin
  LDone := 0;
  while LDone < AWidth do
  begin
    LChunk := AWidth - LDone;
    if LChunk > kSpaceChunk then
      LChunk := kSpaceChunk;
    ABuf.SetStringP(AX + LDone, ARow, @GSpaces[0], LChunk, MaxInt, ABase);
    Inc(LDone, LChunk);
  end;
end;

{ ── 哈希混入：零分配、可复现 ── }
function MixQ(ASeed, AValue: QWord): QWord; inline;
begin
  Result := (ASeed xor AValue) * FNV1A64_PRIME;
end;

function MixI(ASeed: QWord; AValue: Integer): QWord; inline;
begin
  Result := MixQ(ASeed, QWord(Cardinal(AValue)));
end;

function StyleKey(const ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle): QWord;
var
  I: Integer;
  LFlags: QWord;
begin
  Result := Fnv1a64Of(ABase, SizeOf(TStyle));
  Result := MixQ(Result, QWord(System.Length(APalette)));
  for I := 0 to System.Length(APalette) - 1 do
  begin
    Result := MixQ(Result, Fnv1a64Of(APalette[I].Fg, SizeOf(TColor)));
    { 属性逐位入键：改 Bold/Italic/Underline 必然换键，行缓存不得假命中 }
    LFlags := 0;
    if APalette[I].Bold then
      LFlags := LFlags or 1;
    if APalette[I].Italic then
      LFlags := LFlags or 2;
    if APalette[I].Underline then
      LFlags := LFlags or 4;
    Result := MixQ(Result, LFlags);
  end;
end;

function TuiSelRunsHash(ARuns: PTuiSelRun; ACount: Integer): QWord;
var
  I: Integer;
  N: SizeInt;
begin
  Result := FNV1A64_OFFSET;
  if (ARuns = nil) or (ACount <= 0) then
    Exit;
  for I := 0 to ACount - 1 do
  begin
    Result := Fnv1a64Update(Result, @ARuns[I].ColFrom, SizeOf(ARuns[I].ColFrom));
    Result := Fnv1a64Update(Result, @ARuns[I].ColTo, SizeOf(ARuns[I].ColTo));
  end;
  N := ACount;
  Result := Fnv1a64Update(Result, @N, SizeOf(N));
end;

function TuiRowInvertStyle(const A: TStyle): TStyle;
begin
  Result := A;
  Result.Fg := A.Bg;
  Result.Bg := A.Fg;
end;

{ token 样式应用单点（E3-T8 F13）：前景按 AUseFg 覆盖，三个属性以增量
  位并入（`WithModifier` 同时清同位 SubMod——token 显式属性胜过基样式抑制）。
  tkText 保留基色（既有语义：普通文本 = 块基础色），属性仍照常应用。 }
function TuiRowStyleWith(const ABase: TStyle; const A: TTuiSyntaxStyle;
  AUseFg: Boolean): TStyle; inline;
begin
  Result := ABase;
  if AUseFg then
    Result.Fg := A.Fg;
  if A.Bold then
    Result := Result.WithModifier([mbBold]);
  if A.Italic then
    Result := Result.WithModifier([mbItalic]);
  if A.Underline then
    Result := Result.WithModifier([mbUnderlined]);
end;

function TuiRowTokId(ABlock, ALine, ASeg: Integer): Int64;
var
  L: QWord;
begin
  if ABlock < 0 then
    Exit(0);
  L := MixQ(QWord(Cardinal(ABlock)), QWord(Cardinal(ALine) + 1));
  L := MixQ(L, QWord(Cardinal(ASeg)));
  Result := Int64(L);
end;

function TuiRowMap(AP: PAnsiChar; ALen, AWidth: Integer;
  var AColMap: TColMapArray; out AScanned: Integer): Integer;
var
  LPos, LStepB, LStepW, I: Integer;
begin
  if ALen < 0 then
    ALen := 0;
  if AP = nil then
    ALen := 0;
  if System.Length(AColMap) < ALen + 1 then
    System.SetLength(AColMap, ALen + 1);
  AColMap[0] := 0;
  LPos := 0;
  Result := 0;
  while LPos < ALen do
  begin
    { 窗口：已覆盖可见列右缘即停（不可见后缀不扫） }
    if (AWidth > 0) and (Result >= AWidth) then
      Break;
    if not RowDisplayStep(AP, ALen, LPos, LStepB, LStepW) then
      Break;
    for I := 1 to LStepB do
      if LPos + I <= ALen then
        AColMap[LPos + I] := Result + LStepW;
    Inc(LPos, LStepB);
    Inc(Result, LStepW);
  end;
  AScanned := LPos;
end;

{ 软换行断点纯算法（E3-T6）：单遍走 RowDisplayStep，列宽按段累加；
  复用调用方数组容量，稳态零分配。 }
function TuiWrapBreaks(AP: PAnsiChar; ALen, ACols: Integer;
  var ABreaks: TTuiWrapBreaks): Integer;
var
  LPos, LStepB, LStepW, LSegW, LCount: Integer;

  procedure AddBreak(AByte: Integer);
  var
    LCap: Integer;
  begin
    LCap := System.Length(ABreaks);
    if LCount >= LCap then
    begin
      if LCap < 8 then
        LCap := 8
      else
        LCap := LCap * 2;
      System.SetLength(ABreaks, LCap);
    end;
    ABreaks[LCount] := AByte;
    Inc(LCount);
  end;

begin
  if (AP = nil) or (ALen < 0) then
    ALen := 0;
  LCount := 0;
  AddBreak(0);
  if (ALen > 0) and (ACols > 0) then
  begin
    LPos := 0;
    LSegW := 0;
    while LPos < ALen do
    begin
      if not RowDisplayStep(AP, ALen, LPos, LStepB, LStepW) then
        Break;
      { 段首（LSegW = 0）不断：宽于 ACols 的单字素独占一段，不产空段 }
      if (LSegW > 0) and (LSegW + LStepW > ACols) then
      begin
        AddBreak(LPos);
        LSegW := 0;
      end;
      Inc(LSegW, LStepW);
      Inc(LPos, LStepB);
    end;
  end;
  Result := LCount;
end;

procedure TuiWrapSegment(const ABreaks: TTuiWrapBreaks; ASegCount,
  ALen, ASeg: Integer; out AStartByte, AEndByte: Integer);
var
  LStart, LEnd: Integer;
begin
  if ALen < 0 then
    ALen := 0;
  { 越界段 = 行尾空段；数组短于声明段数时同样不越界读 }
  if (ASegCount < 1) or (ASeg < 0) or (ASeg >= ASegCount) or
    (ASeg >= System.Length(ABreaks)) then
  begin
    AStartByte := ALen;
    AEndByte := ALen;
    Exit;
  end;
  LStart := ABreaks[ASeg];
  if LStart < 0 then
    LStart := 0
  else if LStart > ALen then
    LStart := ALen;
  if ASeg + 1 < ASegCount then
    LEnd := ABreaks[ASeg + 1]
  else
    LEnd := ALen;
  if LEnd < LStart then
    LEnd := LStart
  else if LEnd > ALen then
    LEnd := ALen;
  AStartByte := LStart;
  AEndByte := LEnd;
end;

function TuiWrapSegOf(const ABreaks: TTuiWrapBreaks; ASegCount,
  AByte: Integer): Integer;
var
  LLo, LHi, LMid, LCount: Integer;
begin
  LCount := ASegCount;
  if LCount > System.Length(ABreaks) then
    LCount := System.Length(ABreaks);
  if LCount < 1 then
    Exit(0);
  { 找最后一个起点 <= AByte 的段：负字节落段 0，行尾/越界落末段 }
  LLo := 0;
  LHi := LCount - 1;
  while LLo < LHi do
  begin
    LMid := (LLo + LHi + 1) div 2;
    if ABreaks[LMid] <= AByte then
      LLo := LMid
    else
      LHi := LMid - 1;
  end;
  Result := LLo;
end;

{ 行写核心（token/选区/字素吸附；列映射已建，只读 0..AScanned）。
  段写受缓冲右缘钳制（与旧 RenderRow 同语义）；AMapWidth = 已扫显示宽。 }
procedure TuiRowWriteMapped(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ATokens: PTuiTokenSpan; ATokCount: Integer;
  ABase: TStyle; const APalette: array of TTuiSyntaxStyle;
  var AColMap: TColMapArray; AScanned, AMapWidth: Integer; AFill: Boolean);
const
  kTabFill: array[1..CODE888_TUI_TAB_WIDTH] of AnsiChar = '    ';
var
  I, LCol, LColTo, LByteCur, LByteTo: Integer;
  LRunFrom, LRunTo: Integer;
  LTokI, LTokFrom, LTokTo: Integer;
  LStyle: TStyle;
  LEnd, LLen: Integer;
  LLenClamp: Integer;
  LPos, LWidth, LStepB, LStepW: Integer;
  LHasTab: Boolean;
  LFillFrom: Integer;
  LTokByteFrom, LTokByteLen, LSegEndByte: Integer;
  LTokFromByte, LSnapPos, LSnapEnd: Integer;

  function ByteToCol(AB: Integer): Integer; inline;
  begin
    if AB <= 0 then
      Exit(0);
    { 窗口外字节（未扫后缀）统一记到已扫宽：读取永不越过已建前缀 }
    if AB >= AScanned then
      Exit(AMapWidth);
    Result := AColMap[AB];
  end;

  function ColToByte(AC: Integer): Integer; inline;
  var
    Lo, Hi, Mid: Integer;
  begin
    if AC <= 0 then
      Exit(0);
    if AC >= AMapWidth then
      Exit(AScanned);
    Lo := 0;
    Hi := AScanned;
    while Lo < Hi do
    begin
      Mid := (Lo + Hi + 1) div 2;
      if AColMap[Mid] <= AC then
        Lo := Mid
      else
        Hi := Mid - 1;
    end;
    Result := Lo;
  end;

  { 字素边界吸附（F29）：返回「不小于 AB 的字素边界」字节偏移。
    列映射把字素内部字节记到末列；本函数让字节侧对齐，token 段永不切字素。 }
  function SnapUp(AB: Integer): Integer;
  var
    LB, LW: Integer;
  begin
    if AB <= 0 then
      Exit(0);
    if AB >= LLen then
      Exit(LLen);
    if AB < LSnapPos then
    begin
      LSnapPos := 0;
      LSnapEnd := 0;
    end;
    while AB > LSnapEnd do
    begin
      if not RowDisplayStep(ALine.P, LLen, LSnapEnd, LB, LW) then
      begin
        LSnapPos := LLen;
        LSnapEnd := LLen;
        Break;
      end;
      LSnapPos := LSnapEnd;
      Inc(LSnapEnd, LB);
    end;
    if AB <= LSnapPos then
      Result := LSnapPos
    else
      Result := LSnapEnd;
  end;

  { 写 [AByteFrom, AByteTo) 段：无 tab 行单次直写；含 tab 行段内按 #9 →
    CODE888_TUI_TAB_WIDTH 空格，列推进按 AColMap（宽字符 2 列由映射保证）。 }
  procedure WriteSeg(AByteFrom, AByteTo, ACol: Integer; const AStyle: TStyle);
  var
    K, J, LColAt: Integer;
  begin
    { 窗口硬界：未扫后缀不写（AWidth<=0 时 AScanned=LLen，等价旧行为） }
    if AByteTo > AScanned then
      AByteTo := AScanned;
    if AByteTo <= AByteFrom then
      Exit;
    if not LHasTab then
    begin
      ABuf.SetStringP(AX + ACol, ARow, ALine.P + AByteFrom,
        AByteTo - AByteFrom, MaxInt, AStyle);
      Exit;
    end;
    K := AByteFrom;
    LColAt := ACol;
    while K < AByteTo do
      if ALine.P[K] = #9 then
      begin
        ABuf.SetStringP(AX + LColAt, ARow, PAnsiChar(@kTabFill[1]),
          CODE888_TUI_TAB_WIDTH, MaxInt, AStyle);
        Inc(LColAt, CODE888_TUI_TAB_WIDTH);
        Inc(K);
      end
      else
      begin
        J := K + 1;
        while (J < AByteTo) and (ALine.P[J] <> #9) do
          Inc(J);
        ABuf.SetStringP(AX + LColAt, ARow, ALine.P + K, J - K, MaxInt, AStyle);
        Inc(LColAt, AColMap[J] - AColMap[K]);
        K := J;
      end;
  end;

begin
  LLen := ALine.Len;
  if (ALine.P = nil) or (LLen < 0) then
    LLen := 0;
  if LLen > AScanned then
    LLenClamp := AScanned
  else
    LLenClamp := LLen;
  LHasTab := False;
  for I := 0 to LLenClamp - 1 do
    if ALine.P[I] = #9 then
    begin
      LHasTab := True;
      Break;
    end;
  LEnd := AMapWidth;
  if (AWidth > 0) and (LEnd > AWidth) then
    LEnd := AWidth;
  { 只清行体右侧尾段：行体覆盖的列由写段负责（宽字残留由 TextSpanWriteRow
    的 Prepare 清理），整行清底会把 47×200 格中最长的一段白扫两遍。 }
  if AFill and (AWidth > 0) then
  begin
    LFillFrom := AMapWidth;
    if LFillFrom > AWidth then
      LFillFrom := AWidth;
    if LFillFrom < AWidth then
      FillRowSpaces(ABuf, AX + LFillFrom, ARow, AWidth - LFillFrom, ABase);
  end;
  { 选区优先（与旧 RenderRow 同序）：无 token 但有选区时仍走反色覆盖路径，
    否则整行选区在 lgNone / 零 token 行上会被基底直写吞掉。 }
  if ((ATokens = nil) or (ATokCount <= 0)) and (ALine.SelCount <= 0) then
  begin
    if LLenClamp > 0 then
      WriteSeg(0, LLenClamp, 0, ABase);
    Exit;
  end;
  LSnapPos := 0;
  LSnapEnd := 0;
  if ALine.SelCount <= 0 then
  begin
    LByteCur := 0;
    LTokI := 0;
    LCol := 0;
    while LCol < LEnd do
    begin
      while LTokI < ATokCount do
      begin
        LTokByteFrom := ATokens[LTokI].ByteFrom;
        LTokByteLen := ATokens[LTokI].ByteLen;
        if LTokByteFrom < 0 then LTokByteFrom := 0;
        if LTokByteFrom > LLen then LTokByteFrom := LLen;
        if LTokByteLen < 0 then LTokByteLen := 0;
        if LTokByteFrom + LTokByteLen > LLen then
          LTokByteLen := LLen - LTokByteFrom;
        LTokTo := ByteToCol(SnapUp(LTokByteFrom + LTokByteLen));
        if LTokTo > LCol then
          Break;
        Inc(LTokI);
      end;
      if LTokI >= ATokCount then
      begin
        if LByteCur < LLenClamp then
          WriteSeg(LByteCur, LLenClamp, LCol, ABase);
        Break;
      end;
      LTokByteFrom := ATokens[LTokI].ByteFrom;
      LTokByteLen := ATokens[LTokI].ByteLen;
      if LTokByteFrom < 0 then LTokByteFrom := 0;
      if LTokByteFrom > LLen then LTokByteFrom := LLen;
      if LTokByteLen < 0 then LTokByteLen := 0;
      if LTokByteFrom + LTokByteLen > LLen then
        LTokByteLen := LLen - LTokByteFrom;
      { F29 边界吸附：字节侧与列侧同向取整 }
      LTokFromByte := SnapUp(LTokByteFrom);
      LSegEndByte := SnapUp(LTokByteFrom + LTokByteLen);
      LTokFrom := ByteToCol(LTokFromByte);
      LTokTo := ByteToCol(LSegEndByte);
      if LTokFrom >= LEnd then
      begin
        if LByteCur < LLenClamp then
          WriteSeg(LByteCur, LLenClamp, LCol, ABase);
        Break;
      end;
      if LTokFrom > LCol then
      begin
        LByteTo := LTokFromByte;
        if LByteTo > LByteCur then
          WriteSeg(LByteCur, LByteTo, LCol, ABase);
        LCol := LTokFrom;
        LByteCur := LByteTo;
      end;
      if LSegEndByte > LByteCur then
      begin
        LStyle := ABase;
        if Ord(ATokens[LTokI].Kind) < System.Length(APalette) then
          LStyle := TuiRowStyleWith(ABase, APalette[Ord(ATokens[LTokI].Kind)],
            ATokens[LTokI].Kind <> tkText);
        WriteSeg(LByteCur, LSegEndByte, LCol, LStyle);
      end;
      LCol := LTokTo;
      LByteCur := LSegEndByte;
      Inc(LTokI);
    end;
    Exit;
  end;
  LCol := 0;
  LByteCur := 0;
  for I := 0 to ALine.SelCount - 1 do
  begin
    LRunFrom := ALine.SelRuns[I].ColFrom;
    LRunTo := ALine.SelRuns[I].ColTo;
    if LRunFrom > LCol then
    begin
      LByteTo := ColToByte(LRunFrom);
      if LByteTo > LByteCur then
        WriteSeg(LByteCur, LByteTo, LCol, ABase);
      LCol := LRunFrom;
      LByteCur := LByteTo;
      if LCol >= LEnd then
        Break;
    end;
    LColTo := LRunTo;
    if LColTo > LEnd then
      LColTo := LEnd;
    LByteTo := ColToByte(LColTo);
    if LByteTo > LByteCur then
      WriteSeg(LByteCur, LByteTo, LCol, TuiRowInvertStyle(ABase));
    LCol := LColTo;
    LByteCur := LByteTo;
    if LCol >= LEnd then
      Break;
  end;
  if LCol < LEnd then
    if LByteCur < LLenClamp then
      WriteSeg(LByteCur, LLenClamp, LCol, ABase);
end;

procedure TuiRowWrite(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  var AColMap: TColMapArray; AFill: Boolean);
var
  LScanned, LWidth: Integer;
begin
  if ABuf = nil then
    Exit;
  if (ARow < 0) or (ARow >= ABuf.Height) then
    Exit;
  LWidth := TuiRowMap(ALine.P, ALine.Len, AWidth, AColMap, LScanned);
  TuiRowWriteMapped(ABuf, ARow, AX, AWidth, ALine, ALine.Tokens,
    ALine.TokCount, ABase, APalette, AColMap, LScanned, LWidth, AFill);
end;

{ ── TRowRenderService ── }

constructor TRowRenderService.Create(ATokens: TTuiTokensInto);
var
  I: Integer;
begin
  inherited Create;
  FTokens := ATokens;
  FCap := CODE888_TUI_ROWTOKEN_CACHE_CAP;
  if FCap < 1 then
    FCap := 1;
  System.SetLength(FRows, FCap);
  { token 池：FCap 集 × kTokWays 路（行身份定集，集内轮转换出） }
  FTokSets := FCap;
  System.SetLength(FTok, FTokSets * kTokWays);
  System.SetLength(FVictim, FTokSets);
  for I := 0 to FTokSets - 1 do
    FVictim[I] := 0;
  FillChar(FCounters, SizeOf(FCounters), 0);
end;

destructor TRowRenderService.Destroy;
begin
  System.SetLength(FVictim, 0);
  System.SetLength(FTok, 0);
  System.SetLength(FRows, 0);
  inherited Destroy;
end;

function TRowRenderService.SlotOf(ARow: Integer): PRowSlot;
begin
  Result := @FRows[ARow mod FCap];
end;

function TRowRenderService.Counters: TTuiRowCounters;
begin
  Result := FCounters;
end;

function TRowRenderService.TokensFor(const ALine: TTuiRowView;
  ALen: Integer; AHash: QWord; out ACount: Integer): PTuiTokenSpan;
var
  LKey: QWord;
  LSet, LIdx, LNeed, LGot, I: Integer;
begin
  ACount := 0;
  Result := nil;
  if FTokens = nil then
  begin
    { 调用方直供 token 视图：不复制、不缓存（借用仅在本次调用有效） }
    ACount := ALine.TokCount;
    Exit(ALine.Tokens);
  end;
  if (ALine.Lang = lgNone) or (ALen <= 0) then
  begin
    { 无语言/空行：分词面恒空，不触供词、不计数（与旧 lgNone 早退同义） }
    Exit(nil);
  end;
  LKey := MixQ(AHash, QWord(Cardinal(ALen)));
  LKey := MixQ(LKey, QWord(Ord(ALine.Lang)));
  LKey := MixQ(LKey, QWord(ALine.TokGen));
  LKey := MixQ(LKey, QWord(ALine.SourceTag));
  LKey := MixQ(LKey, QWord(Ord(ALine.Source)));
  LKey := MixQ(LKey, QWord(ALine.TokId));
  { +1：空槽键恒 0，注入后键恒非 0，空槽不会被误命中（单射，不漏不撞） }
  LKey := LKey + 1;
  { 定路：行身份（编辑行号 = 稠密；块/行/段 = 混合）→ 集；集内线性扫路数槽。
    「可见行数 ≤ 集数」时无同集冲突 → 滚动回看零供词；超界只按路轮转换出。 }
  LSet := Integer(QWord(ALine.TokId) mod QWord(FTokSets));
  for I := 0 to kTokWays - 1 do
  begin
    LIdx := LSet * kTokWays + I;
    if FTok[LIdx].Key = LKey then
    begin
      Inc(FCounters.TokHits);
      ACount := FTok[LIdx].Count;
      if ACount > 0 then
        Exit(@FTok[LIdx].Tokens[0])
      else
        Exit(nil);
    end;
  end;
  Inc(FCounters.TokCalls);
  if FVictim[LSet] >= kTokWays then
    FVictim[LSet] := 0;
  LIdx := LSet * kTokWays + FVictim[LSet];
  Inc(FVictim[LSet]);
  if System.Length(FTok[LIdx].Tokens) < 64 then
    System.SetLength(FTok[LIdx].Tokens, 64);
  FTokens(ALine.P, ALen, ALine.Lang, ALine.TokGen, @FTok[LIdx].Tokens[0],
    System.Length(FTok[LIdx].Tokens), LNeed);
  if LNeed > System.Length(FTok[LIdx].Tokens) then
  begin
    System.SetLength(FTok[LIdx].Tokens, LNeed);
    FTokens(ALine.P, ALen, ALine.Lang, ALine.TokGen, @FTok[LIdx].Tokens[0],
      LNeed, LGot);
  end;
  FTok[LIdx].Key := LKey;
  FTok[LIdx].Count := LNeed;
  ACount := LNeed;
  if LNeed > 0 then
    Result := @FTok[LIdx].Tokens[0]
  else
    Result := nil;
end;

procedure TRowRenderService.EnsureColMap(ASlot: PRowSlot;
  const ALine: TTuiRowView; ALen, AWidth: Integer; AHash: QWord);
var
  LKey: QWord;
begin
  LKey := MixQ(AHash, QWord(Cardinal(ALen)));
  LKey := MixQ(LKey, QWord(Cardinal(AWidth)));
  if ASlot^.ColValid and (ASlot^.ColKey = LKey) then
    Exit;
  ASlot^.ColWidth := TuiRowMap(ALine.P, ALen, AWidth, ASlot^.ColMap,
    ASlot^.ColScanned);
  ASlot^.ColValid := True;
  ASlot^.ColKey := LKey;
end;

procedure TRowRenderService.CaptureProbes(ABuf: TBuffer; ARow, AX, AWidth,
  ALen: Integer; AFill: Boolean; ASlot: PRowSlot);
var
  LVisW, LCol, I, N: Integer;
  LBytes: array[0..2] of Integer;
  LCand: array[0..2] of Integer;

  procedure AddProbe(ACol: Integer);
  var
    K: Integer;
  begin
    if (ACol < 0) or (ACol >= LVisW) or (ASlot^.ProbeCount >= kProbeMax) then
      Exit;
    for K := 0 to ASlot^.ProbeCount - 1 do
      if ASlot^.ProbeX[K] = ACol then
        Exit;
    ASlot^.ProbeX[ASlot^.ProbeCount] := AX + ACol;
    ASlot^.ProbeCell[ASlot^.ProbeCount] := ABuf.CellAt(AX + ACol, ARow)^;
    Inc(ASlot^.ProbeCount);
  end;

begin
  ASlot^.ProbeCount := 0;
  LVisW := ABuf.Width - AX;
  if (AWidth > 0) and (AWidth < LVisW) then
    LVisW := AWidth;
  if LVisW < 0 then
    LVisW := 0;
  if LVisW = 0 then
    Exit;
  if AFill then
  begin
    AddProbe(0);
    AddProbe(LVisW div 2);
    AddProbe(LVisW - 1);
  end;
  if ALen > 0 then
  begin
    LBytes[0] := 0;
    LBytes[1] := ALen div 2;
    LBytes[2] := ALen - 1;
    for I := 0 to 2 do
    begin
      LCand[I] := -1;
      if LBytes[I] < ASlot^.ColScanned then
        LCand[I] := ASlot^.ColMap[LBytes[I]];
    end;
    N := 0;
    for I := 0 to 2 do
      if LCand[I] >= 0 then
      begin
        LCol := LCand[I];
        AddProbe(LCol);
        Inc(N);
      end;
    if N = 0 then
      AddProbe(0);
  end
  else
    AddProbe(0);
end;

function TRowRenderService.ProbesMatch(ABuf: TBuffer; ARow: Integer;
  ASlot: PRowSlot): Boolean;
var
  I: Integer;
begin
  Result := False;
  if ASlot^.ProbeCount = 0 then
    Exit(True);
  for I := 0 to ASlot^.ProbeCount - 1 do
    if not CellEquals(ABuf.CellAt(ASlot^.ProbeX[I], ARow)^,
      ASlot^.ProbeCell[I]) then
      Exit(False);
  Result := True;
end;

procedure TRowRenderService.WriteCore(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ATokens: PTuiTokenSpan; ATokCount: Integer;
  ABase: TStyle; const APalette: array of TTuiSyntaxStyle;
  var AColMap: TColMapArray; AScanned, AMapWidth: Integer; AFill: Boolean);
begin
  TuiRowWriteMapped(ABuf, ARow, AX, AWidth, ALine, ATokens, ATokCount,
    ABase, APalette, AColMap, AScanned, AMapWidth, AFill);
end;

function TRowRenderService.RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle; AFill: Boolean;
  ASkipReadback: Boolean): Boolean;
var
  LSlot: PRowSlot;
  LLen, LTokCount: Integer;
  LTokPtr: PTuiTokenSpan;
  LHash, LSelHash, LKey: QWord;
begin
  Result := False;
  if (ABuf = nil) or (ARow < 0) or (ARow >= ABuf.Height) then
    Exit;
  LSlot := SlotOf(ARow);
  LLen := ALine.Len;
  if (ALine.P = nil) or (LLen < 0) then
    LLen := 0;
  if LLen > 0 then
    LHash := Fnv1a64Of(ALine.P^, LLen)
  else
    LHash := FNV1A64_OFFSET;
  LSelHash := ALine.SelHash;
  if (LSelHash = 0) and (ALine.SelCount > 0) then
    LSelHash := TuiSelRunsHash(ALine.SelRuns, ALine.SelCount);
  LKey := MixQ(LHash, QWord(Cardinal(LLen)));
  LKey := MixQ(LKey, LSelHash);
  LKey := MixI(LKey, ALine.CaretByte);
  LKey := MixQ(LKey, QWord(Ord(ALine.Source)));
  LKey := MixQ(LKey, QWord(ALine.SourceTag));
  LKey := MixQ(LKey, QWord(Ord(ALine.Lang)));
  LKey := MixQ(LKey, QWord(ALine.TokGen));
  LKey := MixQ(LKey, QWord(ALine.TokId));
  LKey := MixQ(LKey, StyleKey(ABase, APalette));
  LKey := MixI(LKey, ARow);
  LKey := MixI(LKey, AX);
  LKey := MixI(LKey, AWidth);
  if AFill then
    LKey := MixQ(LKey, 1)
  else
    LKey := MixQ(LKey, 0);
  if LSlot^.HasKey and (LSlot^.Key = LKey) then
  begin
    if ASkipReadback or ProbesMatch(ABuf, ARow, LSlot) then
    begin
      Inc(FCounters.RowHits);
      Exit(True);
    end;
  end;
  Inc(FCounters.RowMiss);
  EnsureColMap(LSlot, ALine, LLen, AWidth, LHash);
  LTokPtr := TokensFor(ALine, LLen, LHash, LTokCount);
  WriteCore(ABuf, ARow, AX, AWidth, ALine, LTokPtr, LTokCount,
    ABase, APalette, LSlot^.ColMap, LSlot^.ColScanned, LSlot^.ColWidth, AFill);
  CaptureProbes(ABuf, ARow, AX, AWidth, LLen, AFill, LSlot);
  LSlot^.Key := LKey;
  LSlot^.HasKey := True;
end;

procedure TRowRenderService.Invalidate(ARow: Integer);
begin
  if ARow < 0 then
    Exit;
  SlotOf(ARow)^.HasKey := False;
  SlotOf(ARow)^.ProbeCount := 0;
end;

procedure TRowRenderService.InvalidateAll;
var
  I: Integer;
begin
  for I := 0 to FCap - 1 do
  begin
    FRows[I].HasKey := False;
    FRows[I].ColValid := False;
    FRows[I].ProbeCount := 0;
  end;
  for I := 0 to FTokSets - 1 do
    FVictim[I] := 0;
  for I := 0 to System.Length(FTok) - 1 do
  begin
    FTok[I].Key := 0;
    FTok[I].Count := 0;
  end;
  FillChar(FCounters, SizeOf(FCounters), 0);
end;

initialization
  FillChar(GSpaces[0], SizeOf(GSpaces), Ord(' '));

end.
