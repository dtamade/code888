unit code888.tui.rowrender;

{**
 * E3-T3 单源行渲染服务（冻结接口见 docs/tui/CONTRACT.md §49）。
 *
 * 四件能力：
 *   ① 零拷贝行视图 `TTuiRowView`（P/Len + token/选区借用视图，不拥有）；
 *   ② 行缓存：键 = 全部渲染输入（内容哈希/长度/选区哈希/源域+源
 *      标识/语言/语法世代/基底样式+调色板哈希/行号+原点+宽度+填充位）；
 *      键全等且缓冲回读抽检一致才命中——命中不触缓冲、不取 token、不算列映射；
 *   ③ token 池：`TTuiTokensInto` 单源供词，逐行槽位缓冲复用（稳态零堆分配），
 *      键 =（内容哈希, 长度, 语言, 语法世代, 源域, 源标识）；
 *   ④ 列映射窗口：`AWidth > 0` 时只扫到可见列右缘（不可见后缀不付费）；
 *      `AWidth <= 0` 与旧 `RenderRow` 逐字节等价（等价安全网腿钉死）。
 *
 * 注：软换行断点纯算法（E3-T6）归 `code888.tui.selection`（宽度步进同源，
 * 编辑态映射与行渲染共用，不造 feature → view 新边）。
 *
 * 计数：`TTuiRowCounters` 四计数（纯整数，无分配）。单线程使用（TUI 线程）；
 * 一页一实例，跨页禁共享别名（缓冲回读兜底跨页覆写）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.base,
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

  { T6.2 L2 诊断下划线区间：列区间 + severity（0=error..3=hint，取
    `TTuiRowDecorStyle.Diag[Severity]` 的下划线色）。行视图借用，不拥有。 }
  TTuiDiagRun = record
    ColFrom, ColTo: Integer;
    Severity: Byte;
  end;
  PTuiDiagRun = ^TTuiDiagRun;

  { 列映射复用池（列 → 显示列；同旧 TColMapArray 语义） }
  TColMapArray = array of Integer;

  TTuiRowSource = (rsEditor, rsScrollback);

  { E3-T8 行装饰位（进行缓存键：装饰变化只失效受影响行，不全屏 miss）。
    rdGutter = gutter 在场（行号/变更标记由消费页画，位仅占键面语义）；
    rdCurrentRow = 当前行 tint（基底换底，选区反色叠其上）；
    rdHit = 命中区间（HitRuns 列区间，当前命中反色 / 其余轻 tint）；
    rdGuide = 缩进参考线（按 `TuiTabWidthGet` 取模列，仅前导空白）；
    rdWhitespace = 空白点（默认关，page 按开关置位）；
    rdMatch = 括号匹配（MatchRuns 列区间，Warn 底）；
    rdFence = 围栏行轻 tint（scrollback 围栏行）；
    rdDiag = 诊断下划线（DiagRuns 列区间，按 severity 取 Diag[..] 的 Ul）。 }
  TTuiRowDecorFlag = (rdGutter, rdCurrentRow, rdHit, rdGuide, rdWhitespace,
    rdMatch, rdFence, rdDiag);
  TTuiRowDecor = set of TTuiRowDecorFlag;

  { 装饰配色（页面按主题构建一次，逐行只传值；行服务不依赖主题单元语义）。 }
  TTuiRowDecorStyle = record
    CurrentRow: TStyle;
    Fence: TStyle;
    Hit: TStyle;
    HitCurrent: TStyle;
    Guide: TStyle;
    Whitespace: TStyle;
    Match: TStyle;
    { T6.2 L2：诊断下划线（只设 Ul，Token 前景/底色保持）。索引 =
      TEditorDiagnosticSeverity（0 error / 1 warning / 2 info / 3 hint）；
      行服务不依赖诊断单元语义，按 run 的 Severity 直接取色。 }
    Diag: array[0..3] of TStyle;
  end;

  { 零拷贝行视图：所有指针/数组均为**借用**，调用期内有效。
    E3-T6 视觉段：ByteFrom/ByteTo = 本视觉行覆盖的行内字节区间（整行渲染
    = 0/Len），ColFrom = ByteFrom 处的行内绝对显示列（续行屏幕列 = 映射列
    − ColFrom；整行渲染 = 0）。三个字段默认 0 即旧「整行」语义。 }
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
    CaretByte: Integer;    { 光标块所在视觉段的离屏字节；-1 = 本段无光标块。
                             光标块由页面在行写后叠加（E3-T8），但该字节进
                             行键：光标离开旧段时旧段必须失效重绘。调用方只在
                             真正画块的段置非负值，故每次移动只失效 1–2 行。 }
    CaretHash: QWord;      { T5.1 多光标：本视觉段内全部光标字节的哈希；0 =
                             单光标/无副光标。与 CaretByte 一起进行键：副光标
                             移动时受影响行失效，未受影响行保持缓存。 }
    ByteFrom: Integer;     { 视觉段起（行内字节；整行 = 0） }
    ByteTo: Integer;       { 视觉段止（不包含；缺省 0 = 整行 = Len） }
    ColFrom: Integer;      { 视觉段起点的行内绝对显示列（整行 = 0） }
    MapCol: Integer;       { 列映射原点：ByteFrom 处的真实行内显示列。wrap 段
                             = ColFrom；水平滚动左缘按字素上取整时 = 该字素
                             的真实列（≥ ColFrom，屏幕列 = MapCol − ColFrom，
                             左侧余列留空）。缺省 0 = 整行。 }
    Decor: TTuiRowDecor;   { 行装饰位（E3-T8）：全 0 = 无装饰，旧调用零变化 }
    HitRuns: PTuiSelRun;   { 命中列出区间（借用；与 SelRuns 同布局） }
    HitCount: Integer;
    HitCur: Integer;       { 当前命中在 HitRuns 的下标；-1 = 本行无当前命中 }
    MatchRuns: PTuiSelRun; { 括号匹配列区间（借用；单列区间，最多 2 段） }
    MatchCount: Integer;
    DiagRuns: PTuiDiagRun; { T6.2 L2 诊断下划线列区间（借用；按 severity 取色） }
    DiagCount: Integer;
    { P2-169 块淡入：0 = 不淡入；1..254 = 线性淡入中（255 不出现，满
      不透明用 0 表示）。FadeBg = 目标底色（主题 Bg；样式自带 Bg 时以
      样式 Bg 为准）。两者行进缓存键，fade 每帧变化只重画受影响行。 }
    Fade: Byte;
    FadeBg: TColor;
    { T2.6 行身份（编辑面）：LineVersioned=True 时
      (SourceTag, row, LineId, LineVersion, Len) 即内容身份，行键可跳过
      逐帧整行 FNV；LineId = core 行叶指针（未编辑行位移不变），版本 = 行叶
      版本（内容改动必变）。scrollback 保留 False 走原内容哈希路径。 }
    LineVersion: Int64;
    LineId: QWord;
    LineVersioned: Boolean;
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
    HashHits: Int64;       { 行内容哈希缓存命中（版本化行零整行 FNV） }
    HashMiss: Int64;       { 行内容哈希缓存未命中/非版本化行（现算） }
    HashBytes: Int64;      { 为行身份键实际读取的行体字节数（T2.7：版本化行须 0） }
  end;

{ 选区区间哈希（FNV-1a 64，零堆分配；空 = 偏移值，与 core 空输入同义） }
function TuiSelRunsHash(ARuns: PTuiSelRun; ACount: Integer): QWord;

{ 反色：交换前景/背景 }
function TuiRowInvertStyle(const A: TStyle): TStyle;

{ 行身份键（token 池）：块/行/段 或 编辑行号 → 稳定 64 位标识。
  ABlock < 0（纯视图行）或无身份调用返回 0（池退化为内容键）。 }
function TuiRowTokId(ABlock, ALine, ASeg: Integer): Int64;

{ 主题 → 行装饰配色单源（页面/scrollback 构建一次；行服务只收值）。 }
function TuiRowDecorStyleFor(const T: TTuiTheme): TTuiRowDecorStyle;

{ 装饰位列区间命中判定（ABuf 叠画前的优先级裁剪：选区/命中优先于
  参考线/空白点/括号匹配）。ARuns 可为 nil。 }
function TuiColInRuns(ACol: Integer; ARuns: PTuiSelRun;
  ACount, AColOff: Integer): Boolean;

{ 建列映射（窗口面）：写 AColMap[AByteFrom..AScanned]，返回已扫显示宽
  （相对 AByteFrom，不含未扫后缀；映射值 = 行内绝对显示列）。
  AWidth > 0 时扫到覆盖 AWidth 列即停；AWidth <= 0 扫全行。
  AByteFrom 必须是字素边界（视觉段起点由断点算法保证）；越界按 [0, ALen] 夹紧。 }
function TuiRowMapSpan(AP: PAnsiChar; ALen, AByteFrom, AColFrom, AWidth: Integer;
  var AColMap: TColMapArray; out AScanned: Integer): Integer;

{ 整行映射（AByteFrom = 0、AColFrom = 0 的 `TuiRowMapSpan`，旧面等价）。 }
function TuiRowMap(AP: PAnsiChar; ALen, AWidth: Integer;
  var AColMap: TColMapArray; out AScanned: Integer): Integer;

{ 单行写入（整行 / 窗口）：token 分色 + 选区反色；AFill = 先以 ABase 填满行
  （编辑页背景）；AWidth <= 0 = 整行映射（与旧 RenderRow 等价）。
  装饰叠加（E3-T8）：基底 tint（当前行/围栏）→ 文本 → 参考线/空白点 →
  选区 → 括号匹配 → 命中（优先级：命中 > 选区 > 匹配 > 参考线/空白 >
  当前行 tint > 基底）。 }
procedure TuiRowWrite(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  var AColMap: TColMapArray; AFill: Boolean);

{ 装饰面：ADecorStyle 提供七类装饰色；ALine.Decor 位决定启用项。 }
procedure TuiRowWriteDecor(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  const ADecorStyle: TTuiRowDecorStyle;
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
      { T2.6 行内容哈希缓存：键 = 源世代 + 屏幕行 + 行叶身份 + 行版本 + 长度。
        版本化行重复渲染零 FNV；行内容/位移任一变化即换键重算。 }
      THashEntry = record
        Valid: Boolean;
        Tag: Int64;
        Row: Integer;
        LineVersion: Int64;
        LineId: QWord;
        Len: Integer;
        Hash: QWord;
      end;
  const
    { 每集路数：集数 = CODE888_TUI_ROWTOKEN_CACHE_CAP（总入口 = CAP × 路数）。
      路数 ≥ 4 时，「可见行数 ≤ 集数」的滚动回看必然零供词（G11 口径）。 }
    kTokWays = 8;
    { 行内容哈希缓存槽（屏幕行直接映射）：≥ 常见窗高，逐帧稳态全命中。 }
    kHashSlots = 512;
  private
    FRows: array of TRowSlot;
    FCap: Integer;
    FTok: array of TTokEntry;
    FTokSets: Integer;
    FVictim: array of Byte;
    FHash: array of THashEntry;
    FTokens: TTuiTokensInto;
    FCounters: TTuiRowCounters;
    function SlotOf(ARow: Integer): PRowSlot;
    function TokensFor(const ALine: TTuiRowView; ALen: Integer;
      AHash: QWord; out ACount: Integer): PTuiTokenSpan;
    function ContentHashOf(ARow: Integer; const ALine: TTuiRowView;
      ALen: Integer): QWord;
    procedure EnsureColMap(ASlot: PRowSlot; const ALine: TTuiRowView;
      ALen, AWidth: Integer; AHash: QWord);
    procedure CaptureProbes(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      ALen, AByteFrom, AByteTo, AColOff: Integer; AFill: Boolean;
      ASlot: PRowSlot);
    function ProbesMatch(ABuf: TBuffer; ARow: Integer;
      ASlot: PRowSlot): Boolean;
    procedure WriteCore(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      const ALine: TTuiRowView; ATokens: PTuiTokenSpan; ATokCount: Integer;
      ABase: TStyle; const APalette: array of TTuiSyntaxStyle;
      const ADecorStyle: TTuiRowDecorStyle;
      var AColMap: TColMapArray; AScanned, AMapWidth: Integer; AFill: Boolean);
  public
    constructor Create(ATokens: TTuiTokensInto);
    destructor Destroy; override;
    { True = 命中（不触缓冲）；False = 重写（ASkipReadback=True 时信任键，
      不做回读校验——仅限调用方自证缓冲未变的场景）。 }
    function RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      const ALine: TTuiRowView; ABase: TStyle;
      const APalette: array of TTuiSyntaxStyle; AFill: Boolean;
      ASkipReadback: Boolean = False): Boolean; overload;
    { 装饰面重载：ADecorStyle 参与行缓存键（装饰变化只失效受影响行）。 }
    function RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
      const ALine: TTuiRowView; ABase: TStyle;
      const APalette: array of TTuiSyntaxStyle;
      const ADecorStyle: TTuiRowDecorStyle; AFill: Boolean;
      ASkipReadback: Boolean = False): Boolean; overload;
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
  { tab 展开空格块（E4 运行时宽 1..CODE888_TUI_TAB_WIDTH_MAX）：经 SetStringP
    写，单元格先重置再套样式——FillH 走 CellApplyStyle 合并旧格，选中 tab 的
    Fg=unset 会残留上一帧文本前景，反色不完整。 }
  kTabFill: array[1..CODE888_TUI_TAB_WIDTH_MAX] of AnsiChar =
    '                ';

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

{ P2-169 淡入：目标底色 = 样式自带 Bg（面板面/选区反色底）优先，
  否则行级 FadeBg（主题 Bg）。只插值色相，修饰位保持原样。 }
function FadeTargetBg(const S: TStyle; AFadeBg: TColor): TColor; inline;
begin
  if S.Bg.Kind = ckRgb then
    Result := S.Bg
  else
    Result := AFadeBg;
end;

function FadeStyle(const S: TStyle; AFadeBg: TColor; AAlpha: Double): TStyle;
var
  LBg: TColor;
begin
  Result := S;
  LBg := FadeTargetBg(S, AFadeBg);
  Result.Fg := ColorInterp(S.Fg, LBg, AAlpha);
  { Ul 未设 = 无下划线色；插值会把 unset 拉成底色，必须保持 unset。 }
  if S.Ul.Kind <> ckUnset then
    Result.Ul := ColorInterp(S.Ul, LBg, AAlpha);
end;

function FadeDecorStyle(const D: TTuiRowDecorStyle; AFadeBg: TColor;
  AAlpha: Double): TTuiRowDecorStyle;
begin
  Result := D;
  Result.CurrentRow := FadeStyle(D.CurrentRow, AFadeBg, AAlpha);
  Result.Fence := FadeStyle(D.Fence, AFadeBg, AAlpha);
  Result.Hit := FadeStyle(D.Hit, AFadeBg, AAlpha);
  Result.HitCurrent := FadeStyle(D.HitCurrent, AFadeBg, AAlpha);
  Result.Guide := FadeStyle(D.Guide, AFadeBg, AAlpha);
  Result.Whitespace := FadeStyle(D.Whitespace, AFadeBg, AAlpha);
  Result.Match := FadeStyle(D.Match, AFadeBg, AAlpha);
  Result.Diag[0] := FadeStyle(D.Diag[0], AFadeBg, AAlpha);
  Result.Diag[1] := FadeStyle(D.Diag[1], AFadeBg, AAlpha);
  Result.Diag[2] := FadeStyle(D.Diag[2], AFadeBg, AAlpha);
  Result.Diag[3] := FadeStyle(D.Diag[3], AFadeBg, AAlpha);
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

{ 诊断 run 哈希（列区间 + severity；行缓存键用）。 }
function TuiDiagRunsHash(ARuns: PTuiDiagRun; ACount: Integer): QWord;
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
    Result := Fnv1a64Update(Result, @ARuns[I].Severity,
      SizeOf(ARuns[I].Severity));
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

function TuiRowDecorStyleFor(const T: TTuiTheme): TTuiRowDecorStyle;
begin
  Result.CurrentRow := ThemeStyleCurrentRow(T);
  Result.Fence := ThemeStyleFenceTint(T);
  Result.Hit := ThemeStyleFindMatch(T);
  Result.HitCurrent := ThemeStyleFindCurrent(T);
  Result.Guide := ThemeStyleGuide(T);
  Result.Whitespace := ThemeStyleWhitespace(T);
  Result.Match := ThemeStyleBracketMatch(T);
  { 诊断下划线只设 Ul：token 前景/底色不动，severity 只改下划线色。 }
  Result.Diag[0] := StyleDefault.WithUnderline(T.Err);
  Result.Diag[1] := StyleDefault.WithUnderline(T.Warn);
  Result.Diag[2] := StyleDefault.WithUnderline(T.Info);
  Result.Diag[3] := StyleDefault.WithUnderline(T.Dim);
end;

function TuiColInRuns(ACol: Integer; ARuns: PTuiSelRun;
  ACount, AColOff: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (ARuns = nil) or (ACount <= 0) then
    Exit;
  for I := 0 to ACount - 1 do
    if (ACol >= ARuns[I].ColFrom - AColOff) and
       (ACol < ARuns[I].ColTo - AColOff) then
      Exit(True);
end;

{ 装饰配色键：逐字段入键（TStyle 含填充字节，整块哈希会受未初始化位影响）。 }
function DecorStyleKey(const D: TTuiRowDecorStyle): QWord;

  function OneStyle(ASeed: QWord; const S: TStyle): QWord;
  begin
    { TStyle 是 packed record（无填充；SizeOf=16 由 core 编译期断言），
      整块哈希与逐字段等价且更省。 }
    Result := MixQ(ASeed, Fnv1a64Of(S, SizeOf(TStyle)));
  end;

begin
  Result := FNV1A64_OFFSET;
  Result := OneStyle(Result, D.CurrentRow);
  Result := OneStyle(Result, D.Fence);
  Result := OneStyle(Result, D.Hit);
  Result := OneStyle(Result, D.HitCurrent);
  Result := OneStyle(Result, D.Guide);
  Result := OneStyle(Result, D.Whitespace);
  Result := OneStyle(Result, D.Match);
  Result := OneStyle(Result, D.Diag[0]);
  Result := OneStyle(Result, D.Diag[1]);
  Result := OneStyle(Result, D.Diag[2]);
  Result := OneStyle(Result, D.Diag[3]);
end;

function DecorKey(const ALine: TTuiRowView): QWord;
var
  LBits: QWord;
  LI: Integer;
  LB: TTuiRowDecorFlag;
begin
  LBits := 0;
  LI := 0;
  for LB := Low(TTuiRowDecorFlag) to High(TTuiRowDecorFlag) do
  begin
    if LB in ALine.Decor then
      LBits := LBits or (QWord(1) shl LI);
    Inc(LI);
  end;
  Result := MixQ(FNV1A64_OFFSET, LBits);
  Result := MixQ(Result, QWord(Cardinal(ALine.HitCount)));
  if ALine.HitCount > 0 then
    Result := MixQ(Result, TuiSelRunsHash(ALine.HitRuns, ALine.HitCount));
  Result := MixI(Result, ALine.HitCur);
  Result := MixQ(Result, QWord(Cardinal(ALine.MatchCount)));
  if ALine.MatchCount > 0 then
    Result := MixQ(Result, TuiSelRunsHash(ALine.MatchRuns, ALine.MatchCount));
  Result := MixQ(Result, QWord(Cardinal(ALine.DiagCount)));
  if ALine.DiagCount > 0 then
    Result := MixQ(Result, TuiDiagRunsHash(ALine.DiagRuns, ALine.DiagCount));
end;

function TuiRowMapSpan(AP: PAnsiChar; ALen, AByteFrom, AColFrom, AWidth: Integer;
  var AColMap: TColMapArray; out AScanned: Integer): Integer;
var
  LPos, LStepB, LStepW, I, LScanTo: Integer;
begin
  if ALen < 0 then
    ALen := 0;
  if AP = nil then
    ALen := 0;
  if AByteFrom < 0 then
    AByteFrom := 0
  else if AByteFrom > ALen then
    AByteFrom := ALen;
  if System.Length(AColMap) < ALen + 1 then
    System.SetLength(AColMap, ALen + 1);
  AColMap[AByteFrom] := AColFrom;
  if AWidth > 0 then
  begin
    LScanTo := AByteFrom + AWidth;
    if LScanTo > ALen then
      LScanTo := ALen;
  end
  else
    LScanTo := ALen;
  { T2.7 纯 ASCII 快路径：窗口内每字节 1 列，列映射 = 相对字节偏移；
    省掉逐字素 `RowDisplayStep`（长行多段视口的映射热点）。非 ASCII
    回退通用扫描。 }
  if (LScanTo > AByteFrom) and
    RowDisplayAsciiSimpleP(AP + AByteFrom, LScanTo - AByteFrom) then
  begin
    for LPos := AByteFrom to LScanTo - 1 do
      AColMap[LPos] := AColFrom + (LPos - AByteFrom);
    AColMap[LScanTo] := AColFrom + (LScanTo - AByteFrom);
    AScanned := LScanTo;
    Exit(LScanTo - AByteFrom);
  end;
  LPos := AByteFrom;
  Result := 0;
  while LPos < ALen do
  begin
    { 窗口：已覆盖可见列右缘即停（不可见后缀不扫） }
    if (AWidth > 0) and (Result >= AWidth) then
      Break;
    if not RowDisplayStep(AP, ALen, LPos, AColFrom + Result, LStepB,
      LStepW) then
      Break;
    for I := 1 to LStepB do
      if LPos + I <= ALen then
        AColMap[LPos + I] := AColFrom + Result + LStepW;
    Inc(LPos, LStepB);
    Inc(Result, LStepW);
  end;
  AScanned := LPos;
end;

function TuiRowMap(AP: PAnsiChar; ALen, AWidth: Integer;
  var AColMap: TColMapArray; out AScanned: Integer): Integer;
begin
  Result := TuiRowMapSpan(AP, ALen, 0, 0, AWidth, AColMap, AScanned);
end;

{ 列映射原点（TTuiRowView.MapCol）：缺省 0 的旧段视图回落 ColFrom。 }
function TuiRowMapOrigin(const ALine: TTuiRowView): Integer;
begin
  Result := ALine.MapCol;
  if (Result = 0) and (ALine.ByteFrom > 0) then
    Result := ALine.ColFrom;
end;

{ 视图段归一（单源）：未设 ByteTo 的零值视图 = 整行；段边界钳制到内容。
  行写与装饰叠加必须同域——装饰扫描若读原始 ByteTo=0 会整行跳过。 }
procedure TuiRowResolveSpan(const ALine: TTuiRowView;
  var AByteFrom, AByteTo, AColOff: Integer);
var
  LLen: Integer;
begin
  LLen := ALine.Len;
  if (ALine.P = nil) or (LLen < 0) then
    LLen := 0;
  if (AByteTo <= AByteFrom) and (LLen > 0) then
  begin
    AByteFrom := 0;
    AByteTo := LLen;
    AColOff := 0;
  end;
  if AByteFrom < 0 then
    AByteFrom := 0
  else if AByteFrom > LLen then
    AByteFrom := LLen;
  if AByteTo < AByteFrom then
    AByteTo := AByteFrom
  else if AByteTo > LLen then
    AByteTo := LLen;
end;

{ 行写核心（token/选区/字素吸附；列映射已建，只读 AByteFrom..AScanned）。
  AByteFrom/AByteTo/AColOff = 视觉段（整行 = 0/Len/0）：段外字符不写，
  屏幕列 = 行内绝对映射列 − AColOff；选区 run 仍按行内绝对列传入。
  段写受缓冲右缘钳制；AMapWidth = 从段首起的已扫显示宽（不含未扫后缀）。 }
procedure TuiRowWriteMapped(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ATokens: PTuiTokenSpan; ATokCount: Integer;
  ABase: TStyle; const APalette: array of TTuiSyntaxStyle;
  const ADecorStyle: TTuiRowDecorStyle;
  var AColMap: TColMapArray; AScanned, AMapWidth: Integer; AFill: Boolean;
  AByteFrom, AByteTo, AColOff: Integer);
var
  I, LCol, LColTo, LByteCur, LByteTo: Integer;
  LRunFrom, LRunTo: Integer;
  LTokI, LTokFrom, LTokTo: Integer;
  LStyle: TStyle;
  LEnd, LLen: Integer;
  LLenClamp, LViewTo: Integer;
  LPos, LWidth, LStepB, LStepW: Integer;
  LHasTab: Boolean;
  LFillFrom, LSegW: Integer;
  LTokByteFrom, LTokByteLen, LSegEndByte: Integer;
  LTokFromByte, LSnapPos, LSnapEnd: Integer;
  LSpanFrom, LOff: Integer;
  LBaseStyle: TStyle;

  { 列映射原点：MapCol 缺省 0 且为段视图（ByteFrom > 0）时回落 ColFrom
    （E3-T6 前旧段视图只设 ColFrom；水平滚动恒显式给 MapCol）。 }
  function MapOrigin: Integer; inline;
  begin
    Result := TuiRowMapOrigin(ALine);
  end;

  function ByteToCol(AB: Integer): Integer; inline;
  begin
    if AB < LSpanFrom then
      Exit(0);                          { 段左外：贴窗口左缘（左裁） }
    { 窗口外字节（未扫后缀）统一记到内容末尾：读取永不越过已建前缀 }
    if AB >= AScanned then
      Exit(LOff + AMapWidth);
    Result := AColMap[AB] - AColOff;
    if Result < 0 then
      Result := 0;
  end;

  function ColToByte(AC: Integer): Integer; inline;
  var
    Lo, Hi, Mid, LTarget: Integer;
  begin
    if AC <= LOff then
      Exit(LSpanFrom);
    if AC >= LOff + AMapWidth then
      Exit(AScanned);
    LTarget := AC + AColOff;
    Lo := LSpanFrom;
    Hi := AScanned;
    while Lo < Hi do
    begin
      Mid := (Lo + Hi + 1) div 2;
      if AColMap[Mid] <= LTarget then
        Lo := Mid
      else
        Hi := Mid - 1;
    end;
    Result := Lo;
  end;

  { 字素边界吸附（F29）：返回「不小于 AB 的字素边界」字节偏移。
    列映射把字素内部字节记到末列；本函数让字节侧对齐，token 段永不切字素。
    视觉段起于字素边界：AB 落在段首之前即吸附到段首。 }
  function SnapUp(AB: Integer): Integer;
  var
    LB, LW: Integer;
  begin
    if AB <= LSpanFrom then
      Exit(LSpanFrom);
    if AB >= LLen then
      Exit(LLen);
    if AB < LSnapPos then
    begin
      LSnapPos := LSpanFrom;
      LSnapEnd := LSpanFrom;
    end;
    while AB > LSnapEnd do
    begin
      if not RowDisplayStep(ALine.P, LLen, LSnapEnd, 0, LB, LW) then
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
    到下一停位的空格（列映射同口径），不按固定宽展开。 }
  procedure WriteSeg(AByteFrom, AByteTo, ACol: Integer; const AStyle: TStyle);
  var
    K, J, LColAt, LTabW, LTabN: Integer;
  begin
    { 窗口硬界：未扫后缀不写（AWidth<=0 时 AScanned=LLen，等价旧行为） }
    if AByteTo > AScanned then
      AByteTo := AScanned;
    if AByteTo > LViewTo then
      AByteTo := LViewTo;              { 视觉段止：不把下一段字节提前写出 }
    if AByteFrom < LSpanFrom then
      AByteFrom := LSpanFrom;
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
    LTabW := TuiTabWidthGet;
    if LTabW < 1 then
      LTabW := 1
    else if LTabW > CODE888_TUI_TAB_WIDTH_MAX then
      LTabW := CODE888_TUI_TAB_WIDTH_MAX;
    while K < AByteTo do
      if ALine.P[K] = #9 then
      begin
        { 起点绝对列 = 段原点 + 屏幕列；tab 到下一停位，不是固定宽。 }
        LTabN := LTabW - ((MapOrigin + LColAt) mod LTabW);
        ABuf.SetStringP(AX + LColAt, ARow, PAnsiChar(@kTabFill[1]),
          LTabN, LTabN, AStyle);
        Inc(LColAt, LTabN);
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
  { 默认零值兼容（单源 TuiRowResolveSpan）：未设 ByteTo 的调用方 = 整行。 }
  TuiRowResolveSpan(ALine, AByteFrom, AByteTo, AColOff);
  LSpanFrom := AByteFrom;
  if AScanned < LSpanFrom then
    AScanned := LSpanFrom;
  { 映射原点相对窗口左缘的偏移（0 = 段首恰在左缘；>0 = 左缘字素被上取整，
    左侧余列留空，宽字素不截半）。 }
  LOff := MapOrigin - AColOff;
  if LOff < 0 then
    LOff := 0;
  { E3-T8 基底 tint：当前行 / 围栏行只换底色（前景与 token 属性不变）。
    在选区反色与命中叠加之前进入基底，故 tint 永不覆盖选区/命中。 }
  LBaseStyle := ABase;
  if rdCurrentRow in ALine.Decor then
    LBaseStyle.Bg := ADecorStyle.CurrentRow.Bg
  else if rdFence in ALine.Decor then
    LBaseStyle.Bg := ADecorStyle.Fence.Bg;
  LViewTo := AByteTo;
  { 视觉段内容宽：非末段（ByteTo < Len）可能因宽字素提前断行，段宽 < AWidth；
    末段/整行时与映射宽相等。宽度回写后右侧空白由下方 AFill 回填。 }
  if (LViewTo < LLen) and (LViewTo < AScanned) then
  begin
    LSegW := AColMap[LViewTo] - MapOrigin;
    if LSegW < AMapWidth then
      AMapWidth := LSegW;
  end;
  LLenClamp := AByteTo;
  if LLenClamp > AScanned then
    LLenClamp := AScanned;
  LHasTab := False;
  for I := LSpanFrom to LLenClamp - 1 do
    if ALine.P[I] = #9 then
    begin
      LHasTab := True;
      Break;
    end;
  LEnd := LOff + AMapWidth;
  if (AWidth > 0) and (LEnd > AWidth) then
    LEnd := AWidth;
  { 只清行体右侧尾段：行体覆盖的列由写段负责（宽字残留由 TextSpanWriteRow
    的 Prepare 清理），整行清底会把 47×200 格中最长的一段白扫两遍。 }
  if AFill and (AWidth > 0) then
  begin
    LFillFrom := LOff + AMapWidth;
    if LFillFrom > AWidth then
      LFillFrom := AWidth;
    if LFillFrom < AWidth then
      FillRowSpaces(ABuf, AX + LFillFrom, ARow, AWidth - LFillFrom, LBaseStyle);
  end;
  { 选区优先（与旧 RenderRow 同序）：无 token 但有选区时仍走反色覆盖路径，
    否则整行选区在 lgNone / 零 token 行上会被基底直写吞掉。 }
  if ((ATokens = nil) or (ATokCount <= 0)) and (ALine.SelCount <= 0) then
  begin
    if LLenClamp > LSpanFrom then
      WriteSeg(LSpanFrom, LLenClamp, LOff, LBaseStyle);
    Exit;
  end;
  LSnapPos := LSpanFrom;
  LSnapEnd := LSpanFrom;
  if ALine.SelCount <= 0 then
  begin
    LByteCur := LSpanFrom;
    LTokI := 0;
    LCol := LOff;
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
          WriteSeg(LByteCur, LLenClamp, LCol, LBaseStyle);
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
          WriteSeg(LByteCur, LLenClamp, LCol, LBaseStyle);
        Break;
      end;
      if LTokFrom > LCol then
      begin
        LByteTo := LTokFromByte;
        if LByteTo > LByteCur then
          WriteSeg(LByteCur, LByteTo, LCol, LBaseStyle);
        LCol := LTokFrom;
        LByteCur := LByteTo;
      end;
      if LSegEndByte > LByteCur then
      begin
        LStyle := LBaseStyle;
        if Ord(ATokens[LTokI].Kind) < System.Length(APalette) then
          LStyle := TuiRowStyleWith(LBaseStyle, APalette[Ord(ATokens[LTokI].Kind)],
            ATokens[LTokI].Kind <> tkText);
        WriteSeg(LByteCur, LSegEndByte, LCol, LStyle);
      end;
      LCol := LTokTo;
      LByteCur := LSegEndByte;
      Inc(LTokI);
    end;
    Exit;
  end;
  LCol := LOff;
  LByteCur := LSpanFrom;
  for I := 0 to ALine.SelCount - 1 do
  begin
    LRunFrom := ALine.SelRuns[I].ColFrom - AColOff;
    LRunTo := ALine.SelRuns[I].ColTo - AColOff;
    if LRunFrom < LOff then
      LRunFrom := LOff;
    if LRunTo > LEnd then
      LRunTo := LEnd;
    if LRunTo <= LRunFrom then
      Continue;                          { 选区完全在视觉段外 }
    if LRunFrom > LCol then
    begin
      LByteTo := ColToByte(LRunFrom);
      if LByteTo > LByteCur then
        WriteSeg(LByteCur, LByteTo, LCol, LBaseStyle);
      LCol := LRunFrom;
      LByteCur := LByteTo;
      if LCol >= LEnd then
        Break;
    end;
    LColTo := LRunTo;
    LByteTo := ColToByte(LColTo);
    if LByteTo > LByteCur then
      WriteSeg(LByteCur, LByteTo, LCol, TuiRowInvertStyle(LBaseStyle));
    LCol := LColTo;
    LByteCur := LByteTo;
    if LCol >= LEnd then
      Break;
  end;
  if LCol < LEnd then
    if LByteCur < LLenClamp then
      WriteSeg(LByteCur, LLenClamp, LCol, LBaseStyle);
end;

{ E3-T8 装饰叠加：在行文本写完之后按优先级叠画。参考线/空白点跳过选区与
  命中列（不破坏选区反色与命中反色）；括号匹配跳过选区与命中；命中最后画。
  所有列均以「行内绝对显示列 − AColOff」计，与 WriteSeg 同域。 }
procedure ApplyRowDecor(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const ADecorStyle: TTuiRowDecorStyle;
  var AColMap: TColMapArray; AScanned, AMapWidth: Integer;
  AByteFrom, AByteTo, AColOff: Integer);
const
  kGuideGlyph: array[0..2] of AnsiChar = #$E2#$94#$82;   { '│' U+2502 }
  kDotGlyph: array[0..1] of AnsiChar = #$C2#$B7;         { '·' U+00B7 }
  kTabGlyph: array[0..2] of AnsiChar = #$E2#$86#$92;     { '→' U+2192 }
var
  LBase, LStyle: TStyle;
  LOff, LEnd, LVisW, LCol, LI, LTo, LKW: Integer;
  LTabW: Integer;
  LP: PAnsiChar;
  LLeading: Boolean;

  function Covered(ACol: Integer): Boolean;
  begin
    Result := TuiColInRuns(ACol, ALine.SelRuns, ALine.SelCount, AColOff) or
      TuiColInRuns(ACol, ALine.HitRuns, ALine.HitCount, AColOff);
  end;

  procedure PutGlyph(ACol: Integer; AGlyph: PAnsiChar; ALen: Integer;
    const AFg: TColor);
  begin
    if (ACol < 0) or (ACol >= LVisW) or Covered(ACol) then
      Exit;
    LStyle := LBase;
    LStyle.Fg := AFg;
    LStyle.AddMod := [];
    LStyle.SubMod := [];
    ABuf.SetStringP(AX + ACol, ARow, AGlyph, ALen, 1, LStyle);
  end;

  procedure ApplyRuns(ARuns: PTuiSelRun; ACount: Integer;
    const AStyle: TStyle; AUseFg: Boolean);
  var
    K, LFrom, LTo2: Integer;
    LRunStyle: TStyle;
  begin
    if (ARuns = nil) or (ACount <= 0) then
      Exit;
    for K := 0 to ACount - 1 do
    begin
      LFrom := ARuns[K].ColFrom - AColOff;
      LTo2 := ARuns[K].ColTo - AColOff;
      if LFrom < 0 then
        LFrom := 0;
      if LTo2 > LVisW then
        LTo2 := LVisW;
      if LTo2 <= LFrom then
        Continue;
      LRunStyle := LBase;
      LRunStyle.Bg := AStyle.Bg;
      if AUseFg then
        LRunStyle.Fg := AStyle.Fg;
      ABuf.SetStyle(TRect.Make(AX + LFrom, ARow, LTo2 - LFrom, 1),
        LRunStyle);
    end;
  end;

begin
  if ABuf = nil then
    Exit;
  if (ARow < 0) or (ARow >= ABuf.Height) then
    Exit;
  if ALine.Decor = [] then
    Exit;
  LTabW := TuiTabWidthGet;
  if LTabW < 1 then
    LTabW := 1;
  LBase := ABase;
  if rdCurrentRow in ALine.Decor then
    LBase.Bg := ADecorStyle.CurrentRow.Bg
  else if rdFence in ALine.Decor then
    LBase.Bg := ADecorStyle.Fence.Bg;
  { 与行写同域：零值视图按整行扫描，否则装饰整行跳过。 }
  TuiRowResolveSpan(ALine, AByteFrom, AByteTo, AColOff);
  LOff := TuiRowMapOrigin(ALine) - AColOff;
  if LOff < 0 then
    LOff := 0;
  LEnd := LOff + AMapWidth;
  LVisW := AWidth;
  if LVisW <= 0 then
    LVisW := AMapWidth;
  if LEnd > LVisW then
    LEnd := LVisW;
  if LEnd <= 0 then
    Exit;
  { 参考线/空白点：只扫可见前缀（未扫后缀不付费） }
  if (rdGuide in ALine.Decor) or (rdWhitespace in ALine.Decor) then
  begin
    LP := ALine.P;
    LTo := AByteTo;
    if LTo > AScanned then
      LTo := AScanned;
    if LTo > ALine.Len then
      LTo := ALine.Len;
    LLeading := True;
    LI := AByteFrom;
    while (LI < LTo) and (LP <> nil) do
    begin
      LCol := AColMap[LI] - AColOff;
      if LCol >= LEnd then
        Break;
      if LP[LI] = #9 then
      begin
        if rdWhitespace in ALine.Decor then
          PutGlyph(LCol, @kTabGlyph[0], SizeOf(kTabGlyph),
            ADecorStyle.Whitespace.Fg);
        if LLeading and (rdGuide in ALine.Decor) and
          (LCol + LTabW - 1 < LEnd) then
        begin
          LKW := LCol + LTabW - 1;
          if ((LKW + 1) mod LTabW = 0) and
            (LKW > LCol) then
            PutGlyph(LKW, @kGuideGlyph[0], SizeOf(kGuideGlyph),
              ADecorStyle.Guide.Fg);
        end;
      end
      else if LP[LI] = ' ' then
      begin
        if (rdWhitespace in ALine.Decor) and (not LLeading or
          ((LCol + 1) mod LTabW <> 0)) then
          PutGlyph(LCol, @kDotGlyph[0], SizeOf(kDotGlyph),
            ADecorStyle.Whitespace.Fg);
        if LLeading and (rdGuide in ALine.Decor) and
          ((LCol + 1) mod LTabW = 0) then
          PutGlyph(LCol, @kGuideGlyph[0], SizeOf(kGuideGlyph),
            ADecorStyle.Guide.Fg);
      end
      else
        LLeading := False;
      Inc(LI);
    end;
  end;
  { 括号匹配：选区/命中优先（跳过被覆盖列） }
  if (rdMatch in ALine.Decor) and (ALine.MatchCount > 0) then
    for LI := 0 to ALine.MatchCount - 1 do
    begin
      LCol := ALine.MatchRuns[LI].ColFrom - AColOff;
      LTo := ALine.MatchRuns[LI].ColTo - AColOff;
      if LCol < 0 then
        LCol := 0;
      if LTo > LVisW then
        LTo := LVisW;
      if (LTo <= LCol) or (LCol >= LEnd) then
        Continue;
      if Covered(LCol) then
        Continue;
      LStyle := ADecorStyle.Match;
      ABuf.SetStyle(TRect.Make(AX + LCol, ARow, LTo - LCol, 1), LStyle);
    end;
  { 命中：非当前命中 = 轻 tint（只换底，保留 token 前景）；当前命中 = 整格
    反色底（与既有查找装饰语义逐字节一致）。 }
  if (rdHit in ALine.Decor) and (ALine.HitCount > 0) then
  begin
    ApplyRuns(ALine.HitRuns, ALine.HitCount, ADecorStyle.Hit, False);
    if (ALine.HitCur >= 0) and (ALine.HitCur < ALine.HitCount) then
      ApplyRuns(ALine.HitRuns + ALine.HitCur, 1, ADecorStyle.HitCurrent, True);
  end;
  { T6.2 L2 诊断下划线：最后叠，只设 Ul（token 前景/命中底色/选区反色全
    保留）；severity → Diag[..] 的下划线色。被裁剪到可见列窗。 }
  if (rdDiag in ALine.Decor) and (ALine.DiagCount > 0) then
  begin
    for LI := 0 to ALine.DiagCount - 1 do
    begin
      LCol := ALine.DiagRuns[LI].ColFrom - AColOff;
      LTo := ALine.DiagRuns[LI].ColTo - AColOff;
      if LCol < 0 then
        LCol := 0;
      if LTo > LVisW then
        LTo := LVisW;
      if LTo <= LCol then
        Continue;
      LStyle := Default(TStyle);
      LStyle.Ul := ADecorStyle.Diag[ALine.DiagRuns[LI].Severity and 3].Ul;
      if ColorIsSet(LStyle.Ul) then
        ABuf.SetStyle(TRect.Make(AX + LCol, ARow, LTo - LCol, 1), LStyle);
    end;
  end;
end;

procedure TuiRowWrite(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  var AColMap: TColMapArray; AFill: Boolean);
var
  LScanned, LWidth, LFrom, LTo: Integer;
  LDecor: TTuiRowDecorStyle;
begin
  if ABuf = nil then
    Exit;
  if (ARow < 0) or (ARow >= ABuf.Height) then
    Exit;
  LFrom := ALine.ByteFrom;
  if LFrom < 0 then
    LFrom := 0
  else if LFrom > ALine.Len then
    LFrom := ALine.Len;
  LTo := ALine.ByteTo;
  if LTo < LFrom then
    LTo := LFrom
  else if LTo > ALine.Len then
    LTo := ALine.Len;
  LWidth := TuiRowMapSpan(ALine.P, ALine.Len, LFrom, TuiRowMapOrigin(ALine),
    AWidth, AColMap, LScanned);
  LDecor := Default(TTuiRowDecorStyle);
  TuiRowWriteMapped(ABuf, ARow, AX, AWidth, ALine, ALine.Tokens,
    ALine.TokCount, ABase, APalette, LDecor, AColMap, LScanned, LWidth, AFill,
    LFrom, LTo, ALine.ColFrom);
  ApplyRowDecor(ABuf, ARow, AX, AWidth, ALine, ABase, LDecor, AColMap,
    LScanned, LWidth, LFrom, LTo, ALine.ColFrom);
end;

procedure TuiRowWriteDecor(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  const ADecorStyle: TTuiRowDecorStyle;
  var AColMap: TColMapArray; AFill: Boolean);
var
  LScanned, LWidth, LFrom, LTo: Integer;
begin
  if ABuf = nil then
    Exit;
  if (ARow < 0) or (ARow >= ABuf.Height) then
    Exit;
  LFrom := ALine.ByteFrom;
  if LFrom < 0 then
    LFrom := 0
  else if LFrom > ALine.Len then
    LFrom := ALine.Len;
  LTo := ALine.ByteTo;
  if LTo < LFrom then
    LTo := LFrom
  else if LTo > ALine.Len then
    LTo := ALine.Len;
  LWidth := TuiRowMapSpan(ALine.P, ALine.Len, LFrom, TuiRowMapOrigin(ALine),
    AWidth, AColMap, LScanned);
  TuiRowWriteMapped(ABuf, ARow, AX, AWidth, ALine, ALine.Tokens,
    ALine.TokCount, ABase, APalette, ADecorStyle, AColMap, LScanned, LWidth,
    AFill, LFrom, LTo, ALine.ColFrom);
  ApplyRowDecor(ABuf, ARow, AX, AWidth, ALine, ABase, ADecorStyle, AColMap,
    LScanned, LWidth, LFrom, LTo, ALine.ColFrom);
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
  System.SetLength(FHash, kHashSlots);
  FillChar(FCounters, SizeOf(FCounters), 0);
end;

destructor TRowRenderService.Destroy;
begin
  System.SetLength(FVictim, 0);
  System.SetLength(FTok, 0);
  System.SetLength(FHash, 0);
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

function TRowRenderService.ContentHashOf(ARow: Integer;
  const ALine: TTuiRowView; ALen: Integer): QWord;
var
  LSlot: ^THashEntry;
begin
  if not ALine.LineVersioned then
  begin
    Inc(FCounters.HashMiss);
    Inc(FCounters.HashBytes, ALen);
    if ALen > 0 then
      Exit(Fnv1a64Of(ALine.P^, ALen));
    Exit(FNV1A64_OFFSET);
  end;
  LSlot := @FHash[ARow mod kHashSlots];
  if LSlot^.Valid and (LSlot^.Tag = ALine.SourceTag) and
    (LSlot^.Row = ARow) and (LSlot^.LineVersion = ALine.LineVersion) and
    (LSlot^.LineId = ALine.LineId) and (LSlot^.Len = ALen) then
  begin
    Inc(FCounters.HashHits);
    Exit(LSlot^.Hash);
  end;
  Inc(FCounters.HashMiss);
  { T2.7：版本化行的内容身份已由 (源世代, 行叶, 行版本, 长度) 唯一确定，
    FNV 只作为稳定混合键，不再逐帧整行读。旧缓存键对同身份线性等价。 }
  Result := FNV1A64_OFFSET;
  Result := MixQ(Result, QWord(ALine.LineVersion));
  Result := MixQ(Result, ALine.LineId);
  Result := MixI(Result, ALen);
  LSlot^.Valid := True;
  LSlot^.Tag := ALine.SourceTag;
  LSlot^.Row := ARow;
  LSlot^.LineVersion := ALine.LineVersion;
  LSlot^.LineId := ALine.LineId;
  LSlot^.Len := ALen;
  LSlot^.Hash := Result;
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
  LKey := MixQ(LKey, QWord(Cardinal(ALine.ByteFrom)));
  LKey := MixQ(LKey, QWord(Cardinal(ALine.ColFrom)));
  LKey := MixQ(LKey, QWord(Cardinal(ALine.MapCol)));
  if ASlot^.ColValid and (ASlot^.ColKey = LKey) then
    Exit;
  ASlot^.ColWidth := TuiRowMapSpan(ALine.P, ALen, ALine.ByteFrom,
    TuiRowMapOrigin(ALine), AWidth, ASlot^.ColMap, ASlot^.ColScanned);
  ASlot^.ColValid := True;
  ASlot^.ColKey := LKey;
end;

procedure TRowRenderService.CaptureProbes(ABuf: TBuffer; ARow, AX, AWidth,
  ALen, AByteFrom, AByteTo, AColOff: Integer; AFill: Boolean;
  ASlot: PRowSlot);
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
  if (AByteTo > AByteFrom) and (ALen > 0) then
  begin
    LBytes[0] := AByteFrom;
    LBytes[1] := AByteFrom + (AByteTo - AByteFrom) div 2;
    LBytes[2] := AByteTo - 1;
    for I := 0 to 2 do
    begin
      LCand[I] := -1;
      if (LBytes[I] >= AByteFrom) and (LBytes[I] < ASlot^.ColScanned) then
      begin
        LCand[I] := ASlot^.ColMap[LBytes[I]] - AColOff;
        if LCand[I] < 0 then
          LCand[I] := -1;
      end;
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
  const ADecorStyle: TTuiRowDecorStyle;
  var AColMap: TColMapArray; AScanned, AMapWidth: Integer; AFill: Boolean);
begin
  TuiRowWriteMapped(ABuf, ARow, AX, AWidth, ALine, ATokens, ATokCount,
    ABase, APalette, ADecorStyle, AColMap, AScanned, AMapWidth, AFill,
    ALine.ByteFrom, ALine.ByteTo, ALine.ColFrom);
  ApplyRowDecor(ABuf, ARow, AX, AWidth, ALine, ABase, ADecorStyle, AColMap,
    AScanned, AMapWidth, ALine.ByteFrom, ALine.ByteTo, ALine.ColFrom);
end;

function TRowRenderService.RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle; AFill: Boolean;
  ASkipReadback: Boolean): Boolean;
var
  LDecor: TTuiRowDecorStyle;
begin
  LDecor := Default(TTuiRowDecorStyle);
  Result := RenderLine(ABuf, ARow, AX, AWidth, ALine, ABase, APalette, LDecor,
    AFill, ASkipReadback);
end;

function TRowRenderService.RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  const ADecorStyle: TTuiRowDecorStyle; AFill: Boolean;
  ASkipReadback: Boolean): Boolean;
var
  LSlot: PRowSlot;
  LLen, LTokCount: Integer;
  LTokPtr: PTuiTokenSpan;
  LHash, LSelHash, LKey: QWord;
  LBase: TStyle;
  LDecor: TTuiRowDecorStyle;
  LPalette: array of TTuiSyntaxStyle;
  LFading: Boolean;
  LAlpha: Double;
  I: Integer;
begin
  Result := False;
  if (ABuf = nil) or (ARow < 0) or (ARow >= ABuf.Height) then
    Exit;
  LSlot := SlotOf(ARow);
  LLen := ALine.Len;
  if (ALine.P = nil) or (LLen < 0) then
    LLen := 0;
  { P2-169：fade 在写前按不透明度预混样式（不写后改格，diff/脏位口径不变）。
    0 = 不淡入；1..254 = 淡入中；越界按不淡入 fail-safe。 }
  LFading := (ALine.Fade >= 1) and (ALine.Fade <= 254);
  if LFading then
  begin
    LAlpha := (255 - ALine.Fade) / 255.0;
    LBase := FadeStyle(ABase, ALine.FadeBg, LAlpha);
    System.SetLength(LPalette, System.Length(APalette));
    for I := 0 to System.Length(APalette) - 1 do
    begin
      LPalette[I] := APalette[I];
      LPalette[I].Fg := ColorInterp(APalette[I].Fg,
        FadeTargetBg(LBase, ALine.FadeBg), LAlpha);
    end;
    LDecor := FadeDecorStyle(ADecorStyle, ALine.FadeBg, LAlpha);
  end
  else
  begin
    LBase := ABase;
    LDecor := ADecorStyle;
  end;
  LHash := ContentHashOf(ARow, ALine, LLen);
  LSelHash := ALine.SelHash;
  if (LSelHash = 0) and (ALine.SelCount > 0) then
    LSelHash := TuiSelRunsHash(ALine.SelRuns, ALine.SelCount);
  LKey := MixQ(LHash, QWord(Cardinal(LLen)));
  LKey := MixQ(LKey, LSelHash);
  { 光标字节进键：只挂真正画块的视觉段（editor 侧口径），块在行外叠加，
    但旧段/旧行必须失效重绘；非光标段恒 -1，光标移动只失效受影响 1–2 行，
    「上下移动 1 行 miss ≤3」不破。 }
  LKey := MixI(LKey, ALine.CaretByte);
  LKey := MixQ(LKey, ALine.CaretHash);
  LKey := MixQ(LKey, QWord(Ord(ALine.Source)));
  LKey := MixQ(LKey, QWord(ALine.SourceTag));
  LKey := MixQ(LKey, QWord(Ord(ALine.Lang)));
  LKey := MixQ(LKey, QWord(ALine.TokGen));
  LKey := MixQ(LKey, QWord(Ord(ALine.TokId)));
  LKey := MixQ(LKey, QWord(ALine.LineVersion));
  LKey := MixQ(LKey, ALine.LineId);
  if ALine.LineVersioned then
    LKey := MixQ(LKey, 1)
  else
    LKey := MixQ(LKey, 0);
  { P2-169：fade 经预混样式自然进键（LBase/LPalette/LDecor 已含不透明度），
    无需额外混入 Fade 数值——同值 fade 产出同键，帧间缓存仍生效。 }
  if LFading then
    LKey := MixQ(LKey, StyleKey(LBase, LPalette))
  else
    LKey := MixQ(LKey, StyleKey(LBase, APalette));
  LKey := MixI(LKey, ARow);
  LKey := MixI(LKey, AX);
  LKey := MixI(LKey, AWidth);
  LKey := MixI(LKey, ALine.ByteFrom);
  LKey := MixI(LKey, ALine.ByteTo);
  LKey := MixI(LKey, ALine.ColFrom);
  LKey := MixI(LKey, ALine.MapCol);
  { tab 展开宽进键：运行期单源虽为启动期一次写，仍按键面自足（门测可切宽
    后同缓冲重绘，旧格不会因缓存命中而留 4 列填充）。 }
  LKey := MixI(LKey, TuiTabWidthGet);
  LKey := MixQ(LKey, DecorKey(ALine));
  LKey := MixQ(LKey, DecorStyleKey(LDecor));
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
  if LFading then
    WriteCore(ABuf, ARow, AX, AWidth, ALine, LTokPtr, LTokCount,
      LBase, LPalette, LDecor, LSlot^.ColMap, LSlot^.ColScanned,
      LSlot^.ColWidth, AFill)
  else
    WriteCore(ABuf, ARow, AX, AWidth, ALine, LTokPtr, LTokCount,
      LBase, APalette, LDecor, LSlot^.ColMap, LSlot^.ColScanned,
      LSlot^.ColWidth, AFill);
  CaptureProbes(ABuf, ARow, AX, AWidth, LLen, ALine.ByteFrom, ALine.ByteTo,
    ALine.ColFrom, AFill, LSlot);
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
  for I := 0 to System.Length(FHash) - 1 do
    FHash[I].Valid := False;
  FillChar(FCounters, SizeOf(FCounters), 0);
end;

initialization
  FillChar(GSpaces[0], SizeOf(GSpaces), Ord(' '));

end.
