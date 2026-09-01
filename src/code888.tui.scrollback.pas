unit code888.tui.scrollback;

{**
 * 虚拟 scrollback 视图模型（M13 S4）。
 *
 * 会话历史 → 块序列（block 投影，对齐 grok scrollback 模型）；
 * 渲染只实例化**视口内行**：定位 O(块数)，渲染 O(视口行)，
 * 与历史总量无关——10 万行滚动不扫全文。
 *
 * 数据源：TSessionSnapshot（不可变深快照）。投影只读，不腐蚀 Session。
 * 通用文本宽度/ANSI 语义解析走 nextpas.core.*（S3 反哺品）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  code888.version,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.img,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.mermaid;   { 刀 47：TMermaidNodeHit（块命中 span 字段） }

type
  TScrollbackKind = (sbUser, sbAgent, sbToolCall, sbToolResult, sbSystem,
    sbError, sbImage);

const
  { 折叠阈值常量表（LAYOUT §5.1；对齐 grok group_max_visible 语义；
    供 session/渲染层构造 TScrollbackFoldOptions；单源 CODE888_SCROLL_*） }
  kFoldToolResultRows = CODE888_SCROLL_FOLD_TOOL_ROWS;
  kFoldGroupMax = CODE888_SCROLL_FOLD_GROUP_MAX;

type
  { sbImage 块负载（刀 23）：data URI 解码后的字节 + 元数据 + 占位几何。
    FitRows 个占位空行占住消息流版面；渲染面按终端协议决定
    「像素直传（kitty f=100）」还是「元数据文本降级」（非 PNG/非 kitty）。 }
  TScrollbackImage = record
    Meta: TTuiImageMeta;   { mime/像素尺寸/字节数/指纹/Valid }
    Ref: string;           { 原始 data URI（降级诊断保留） }
    Bytes: TBytes;         { 解码字节（core PlaceImageEncoded 直传） }
    FitCols: Integer;      { 占位列数（像素模式；0 = 降级模式） }
    FitRows: Integer;      { 占位行数（降级模式 = 1） }
  end;

  { 渲染行特征（行级样式选择；S5 渲染时按 Hint 覆盖块默认样式） }
  TBlockLineHint = (
    blhNormal,    { 默认（按块 Kind 样式） }
    blhDim,       { 弱化（tool 头 / thinking 内容） }
    blhHeader,    { 强调头（file_* 头行） }
    blhDiffAdd,   { diff 新增行 }
    blhDiffDel,   { diff 删除行 }
    blhDiffInfo,  { diff @@ 信息行 }
    blhNote,      { 注释说明（thinking 标记） }
    blhNoWrap);   { 不换行（mermaid art 行：wrap 恒 1 段，超宽裁右不折行） }

  { mermaid affordance 行（刀 37，锚 grok mermaid_content.rs DiagramAffordance）：
    块内某行是 `◇ mermaid   [Copy Source]` 交互行，携带该图 clean 源码。
    单击 [Copy Source] 命中区间 → 复制源码（core TClipboard；无 PNG 管道，
    Open Image / Copy Image Path 挂账）。 }
  TMermaidAffordance = record
    Row: Integer;    { 块内行下标（affordance 行；blhNoWrap） }
    Source: string;  { 该图 fence 体源码（去 fence 行） }
  end;

  { render_mermaid 设置（刀 38，锚 grok `RenderMermaid` 枚举 + mermaid_display）：
    art（Unicode 盒绘）恒渲染（消息投影 ApplyMermaidFences 产），off 仅省
    affordance 交互行（[Copy Source] 按钮行）；auto 默认（grok from_canonical
    "auto" 默认；on ≡ auto——终端能力从不被查询，affordance 行是文本+命中区）。 }
  TRenderMermaid = (rmAuto, rmOn, rmOff);

  { 解析 canonical 词（'auto'/'on'/'off'；未知/空/大小写不符 → 回退 rmAuto，
    对齐 grok from_canonical None → 调用方落默认） }
  function ParseRenderMermaid(const AValue: string): TRenderMermaid;

  { 当前设置 → canonical 字符串（'auto'/'on'/'off'） }
  function RenderMermaidToStr(AMode: TRenderMermaid): string;

  { 设置 → 是否显示 affordance 行（对齐 grok mermaid_display：
    off → SourceOnly（纯 art）；auto/on → Affordances） }
  function TuiShowMermaidAfford(AMode: TRenderMermaid): Boolean;

  { 一个内容块：来源消息 + 逻辑行（ANSI 语义已解析）+ wrap 行数缓存 }
  type
  TScrollbackBlock = record
    Kind: TScrollbackKind;
    MessageId: string;
    Title: string;
    Lines: TAnsiLineArray;
    LineHints: array of TBlockLineHint;  { 与 Lines 平行；nil = 行为全 blhNormal }
    RowCount: Integer;      { 按当前 WrapWidth 的渲染行数 }
    RowOffsets: array of Integer;  { 前缀和：RowOffsets[i] = 前 i 行的渲染行数 }
    Image: TScrollbackImage; { Kind=sbImage 时有效 }
    MermaidAffords: array of TMermaidAffordance;  { 刀 37：mermaid 交互行；nil = 无 }
    { 刀 47：mermaid 节点命中 span（art.NodeHits 投影；折叠/off 重投影 →
      清空 → 命中自然失效）。与 MermaidAffords 平行：行 = 块内逻辑行。 }
    MermaidNodeHits: array of TMermaidNodeHit;
    RawLines: TAnsiLineArray; { 刀 38：投影源（首次 mermaid 投影时保留原始行；
      设置变更重投影从它重建——投影会替换 Lines，fence 行只有原始在）。nil = 未投影过 }
    { K68：思考块标记——pkThinking part / 流式尾思考段投影置位。判定权威
      （Title 自 K67 起承载粗体头提取结果，字面 'thinking' 仅旧构造兼容） }
    IsThink: Boolean;
    ThinkMs: Int64;  { 首段思考窗口时长 ms（part DurationMs 投影；0=未知） }
  end;

  { 渲染行内选中区间（列粒度，宽字符半选按字符列归并） }
  TScrollbackSelRun = record
    ColFrom, ColTo: Integer;
  end;

  { 视口内渲染行（渲染器逐行写 buffer 的最小单位）。
    LogicalLine = 块内逻辑行索引（-1 = 折叠摘要/组级合并等合成行）；
    SegIdx = 该逻辑行 wrap 段号（首段 0；渲染器按行特征加工首段）。 }
  TScrollbackViewLine = record
    BlockIndex: Integer;
    Text: AnsiString;
    Hint: TBlockLineHint;
    LogicalLine: Integer;
    SegIdx: Integer;
    SelRuns: array of TScrollbackSelRun;  { 选中反色区间（渲染行内列 [ColFrom, ColTo)） }
    Lang: TLangId;                        { S17b 语法语言（lgNone = 不 tokenize） }
    Tokens: TTuiTokenArray;               { 视口行 token 流（写行分色用） }
  end;

  { 树级折叠跨度（TREE.md §3.1）：子树块区间 → 视口 1 行摘要（不删块/不动 TotalRows） }
  TTreeFoldSpan = record
    BlockFrom, BlockTo: Integer;  { 闭区间 [BlockFrom, BlockTo] }
    Summary: string;              { 摘要行文本（TreeSummaryText 派生） }
  end;

  { 折叠选项（LAYOUT §5.1 阈值常量表；只影响渲染层视口映射，不动模型 TotalRows） }
  TScrollbackFoldOptions = record
    ToolResultRows: Integer;   { 单块 > 此行数折叠；0 = 禁用 }
    GroupMax: Integer;         { 连续同 kind 块 ≥ 此数合并为 ▸ N more；0 = 禁用 }
    Expanded: array of Int64;  { 展开的块索引（TTuiState.FoldExpanded 派生） }
    TreeSpans: array of TTreeFoldSpan;  { 树级折叠区间（TTuiState.FoldTree 派生） }
    function IsExpanded(AIndex: Integer): Boolean;
  end;

  { ── 门面：布局度量（wrap/行前缀/总数）——隔离宽度计算与虚拟化定位 }
  TBlockRowOffsets = array of Int64;
  TScrollbackLayout = record
  private
    FWrapWidth: Integer;
    FTotalRows: Int64;
    FBlockRowOffsets: TBlockRowOffsets; { K114 前缀：FBlockRowOffsets[i]=sum RowCount[0..i-1]，len=n+1，二分 O(log n) }
  public
    procedure Init(AWrapWidth: Integer);
    procedure RecomputeBlockRow(var ABlocks: array of TScrollbackBlock; AIndex: Integer);
    procedure RecomputeAll(var ABlocks: array of TScrollbackBlock);
    function FindBlockForRow(AViewRow0: Int64; const ABlocks: array of TScrollbackBlock; out ABlock, AWithinRow: Integer): Boolean;
    function BlockStartRow(ABlockIndex: Integer; ATotalRows: Int64; ABlockCount: Integer): Int64;
    procedure IncTotal(AAdded: Int64);
    procedure ShiftOffsets(ALBlock: Integer; const ABlocks: array of TScrollbackBlock);
    property WrapWidth: Integer read FWrapWidth write FWrapWidth;
    property TotalRows: Int64 read FTotalRows;
    property BlockRowOffsets: TBlockRowOffsets read FBlockRowOffsets;
  end;

  { ── 门面：mermaid 投影（render_mermaid + 折叠 keys）——隔离 mermaid耦合 }
  TFoldKeysArray = array of string;
  TScrollbackMermaidFacade = record
  private
    FRenderMermaid: TRenderMermaid;
    FFoldKeys: TFoldKeysArray;
    function SameKeys(const AKeys: array of string): Boolean;
  public
    procedure Init;
    function ShowAfford: Boolean; inline;
    function RenderMermaid: TRenderMermaid; inline;
    procedure AssignKeys(const AKeys: array of string); { 单次 SetLength O(k) 复用，见 SetMermaidFoldKeys 零拷贝证据 }
    procedure ReprojectAll(var ABlocks: array of TScrollbackBlock);
    property FoldKeys: TFoldKeysArray read FFoldKeys;
  end;

  { ── 门面：视口/选区/折叠投影——隔离虚拟化与折叠渲染 }
  TScrollbackViewportFacade = record
  public
    class function Build(AViewRow0: Int64; AHeight: Integer;
      const ABlocks: array of TScrollbackBlock;
      const ALayout: TScrollbackLayout;
      const AFold: TScrollbackFoldOptions;
      out ALines: array of TScrollbackViewLine;
      const ASelection: TTextSelection): Integer; static;
  end;

  TScrollbackModel = class
  private
    FBlocks: array of TScrollbackBlock;
    FLayout: TScrollbackLayout;
    FMermaid: TScrollbackMermaidFacade;
    FStreamThink: string;            { K66 流式尾思考段（'' = 无） }
    FStreamTail: string;             { K65 流式尾文本（'' = 无） }
    procedure RecomputeBlockRow(ABlock: Integer);
    procedure RecomputeTotal;
    function FindBlockForRow(AViewRow0: Int64; out ABlock, AWithinRow: Integer): Boolean;
  public
    constructor Create; overload;
    constructor Create(const ASnap: TSessionSnapshot); overload;
    destructor Destroy; override;

    { 重置并投影整个快照 }
    procedure ProjectSnapshot(const ASnap: TSessionSnapshot);

    { K65/K66 流式尾：任一非空 = 每次投影在尾部追加"进行中 assistant 块"
      ——thinking 段 Title='thinking' 行在前、空行分隔、答案行 '▌' 光标缀尾
      （哨兵 MessageId='__stream__'）；双双 '' = 无。
      由 session 在 UpdateStreamingTail / SetSnapshot 两路统一携带，
      任何重投影天然保持/清除，与快照到达时序解耦 }
    procedure SetStreamTail(const AThink, AText: string);

    { 流式：向末尾消息追加逻辑行（增量维护 TotalRows） }
    procedure AppendLines(AMessageId: string; const ALines: TAnsiLineArray);

    { 窗口宽度变化 → wrap 缓存失效重算 }
    procedure SetWrapWidth(AWidth: Integer);

    { 刀 38：render_mermaid 设置——变更 → 全部已投影 mermaid 块按新设置重投影
      （off 去 affordance 行 / auto·on 加回），全量重算。affordance 交互面
      （TuiMermaidAffordHit）随 MermaidAffords 清空自然失效，无需另行处理。 }
    procedure SetRenderMermaid(AMode: TRenderMermaid);
    function RenderMermaid: TRenderMermaid;

    { 刀 47：整图折叠 key 集（内容指纹 = 图源；session ToggleMermaidFold
      维护）。变更 → 全部已投影 mermaid 块按新 key 集重投影（折叠：art →
      1 摘要行；展开恢复）——与 SetRenderMermaid 同管线同成本。 }
    procedure SetMermaidFoldKeys(const AKeys: array of string);

    { 取视口行（虚拟化核心：只产出视口内行）。返回行数（≤ AHeight）。 }
    function ViewportLines(AViewRow0: Int64; AHeight: Integer;
      out ALines: array of TScrollbackViewLine): Integer;

    { 带折叠选项的视口映射（折叠 = 渲染层截断；TotalRows/定位不变）。
      选区（S13b）随行产出反色区间；Selection = Default(TTextSelection) 时无选区。 }
    function ViewportLinesFold(AViewRow0: Int64; AHeight: Integer;
      const AFold: TScrollbackFoldOptions;
      out ALines: array of TScrollbackViewLine;
      const ASelection: TTextSelection): Integer;

    { 视口渲染行 → 全局逻辑行 + 逻辑行内列（wrap 段偏移 × FWrapWidth + 渲染列，
      列宽字符感知的列坐标；AX 越界 clamp）。返回 False = 越界/空模型。 }
    function ViewRowToLogicalPos(AViewRow0: Int64; ARow, AX: Integer;
      out ALogicalLine: Integer; out ACol: Integer): Boolean;

    { 全局逻辑行（0..LogicalLineCount-1）文本；选择复制/选词用 }
    function LogicalLineText(ALogicalLine: Integer): string;

    function LogicalLineCount: Integer;

    { sticky 头（LAYOUT §5.3）：视口顶部之上最近的 User 块首行；
      返回 BlockIndex = -1 表示无（正停在 User 块头 / 无 User 块）。 }
    function StickyHeader(AViewRow0: Int64): TScrollbackViewLine;

    function BlockCount: Integer;
    function BlockAt(AIndex: Integer): TScrollbackBlock;
    function TotalRows: Int64;
    function WrapWidth: Integer;

    { 块 → 首行显示行号（S39 定位导航：树 BlockFirst → 滚动目标；
      越界 → 末尾 TotalRows） }
    function BlockStartRow(ABlockIndex: Integer): Int64;

    { 行 → 块索引（视口首行折叠开关定位用；无块返回 -1） }
    function RowBlockIndex(AViewRow0: Int64): Integer;

    { 全局逻辑行 → 块索引（前缀和二分；树级折叠/模态定位用；越界 -1） }
    function BlockIndexForLogicalRow(AGlobalLogicalRow: Int64): Integer;
  end;
  { 按消息投影块（供 ProjectSnapshot 内部 + 单条追加）。AShowAfford：
    刀 38 render_mermaid 设置显隐 affordance 行；AFoldKeys：
    刀 47 整图折叠 key 集（图源 ∈ 集 → 折叠为摘要行） }
  procedure ProjectMessage(const AMsg: TMessage; AWrapWidth: Integer;
    var ABlocks: array of TScrollbackBlock; var ACount: Integer;
    AShowAfford: Boolean;
    const AFoldKeys: array of string);

  { 消息 → 块数（与 ProjectMessage 分裂规则一致：assistant 的 tool_use part
    独立成块；无 wrap 依赖，树构建（TREE.md §1）派生 BlockFirst 用） }
  function MessageBlockCount(const AMsg: TMessage): Integer;

  { 块折叠上限（VIEWS.md §2.2 折叠列）：file_* → 头 1 行；thinking → 2 行；
    sbToolResult → AFold.ToolResultRows；其余 0 = 不折叠。 }
  function FoldLimitFor(const ABlock: TScrollbackBlock;
    const AFold: TScrollbackFoldOptions): Integer;

  { diff 内容特征：任一逻辑行以 --- / +++ / @@ 开头（VIEWS.md §2.3） }
  function HasDiffMarkers(const ABlock: TScrollbackBlock): Boolean;

  { 首段行特征加工（thinking ··· 前缀；file_* 头行） }
  procedure DecorateFirstSegment(const ABlock: TScrollbackBlock;
    var AView: TScrollbackViewLine);

  { 刀 37：mermaid affordance 命中测试（块内逻辑行/列 → 下标；-1 无）。
    单击 [Copy Source] 区间 → 复制该图源码（session 分发与门测共用）。 }
  function TuiMermaidAffordHit(const ABlock: TScrollbackBlock;
    ARow, ACol: Integer): Integer;

  { 刀 47：affordance 行下标（行匹配即真；标签区/按钮区区分用——
    单击分发：按钮区复制源码、标签区折叠切换） }
  function TuiMermaidAffordIndexOf(const ABlock: TScrollbackBlock;
    ARow: Integer): Integer;

  { 刀 47：mermaid 节点命中 span 下标（行 + 列区间；-1 = 无）。
    节点点击复制 / 节点 hover 高亮共用同一命中数据（MermaidNodeHits）。 }
  function TuiMermaidNodeHit(const ABlock: TScrollbackBlock;
    ARow, ACol: Integer): Integer;

  { 刀 44：affordance 按钮常量单真源（渲染/命中/hover 高亮共用）。
    kMermaidButtonCol = 显示列 12（'◇ mermaid' 9 显示列 + gap 3；'◇'
    3 字节显示 1 列——显示列语义，非字节 Pos；单源 CODE888_SCROLL_MERMAID_BUTTON_COL）。 }
const
  kMermaidButtonText = '[Copy Source]';
  kMermaidButtonCol = CODE888_SCROLL_MERMAID_BUTTON_COL;

  { 刀 39：affordance 行判定（块内逻辑行是 `◇ mermaid …` 交互行）。
    与 TuiMermaidAffordHit 同源（MermaidAffords 扫描）；纯函数，渲染层
    Lang 授予用（lgMermaidQuiet → 标签弱化）。 }
  function TuiIsMermaidAffordRow(const ABlock: TScrollbackBlock;
    ARow: Integer): Boolean;

  { K67：thinking 块标题——首个闭合 **粗体** 段提取（codex
    extract_first_bold 锚）；无粗体/未闭合/空 → ''（调用方回退
    'thinking'）；超长截断。流式尾与定稿投影共用同一规则 → 收束无缝 }
  function StreamThinkHeader(const AThink: string): string;

  { K68：思考窗口时长文案——grok format_time 锚：<60s 一位小数 'X.Xs'，
    ≥60s 'NmSSs'；AMs<=0 → ''。纯算术避免 locale 小数点 }
  function TuiThoughtDurationText(AMs: Int64): string;

implementation

uses
  nextpas.core.text.grapheme,
  nextpas.core.text.width,
  nextpas.core.text.conv;

const
  kDefaultWrapWidth = CODE888_SCROLL_WRAP_DEFAULT;

{ K67：首个闭合 **粗体** 段；跨 '**' 定界，段内换行终止，48 字符截断 }
function StreamThinkHeader(const AThink: string): string;
const
  kMaxHeader = CODE888_SCROLL_MAX_HEADER;
var
  P, Q: Integer;
begin
  Result := '';
  P := Pos('**', AThink);
  if P = 0 then
    Exit;
  Inc(P, 2);
  Q := P;
  while (Q <= System.Length(AThink)) and
        (System.Copy(AThink, Q, 2) <> '**') and
        (AThink[Q] <> #10) do
    Inc(Q);
  if (Q > System.Length(AThink)) or (AThink[Q] = #10) then
    Exit;   { 未闭合：不取（诚实回退） }
  Result := System.Copy(AThink, P, Q - P);
  if System.Length(Result) > kMaxHeader then
    Result := System.Copy(Result, 1, kMaxHeader);
end;

{ K68：grok ThinkingBlock.format_time 锚——<60s 一位小数，≥60s 分秒连写 }
function TuiThoughtDurationText(AMs: Int64): string;
var
  Secs, Tenths, Mins, Rem: Int64;
begin
  if AMs <= 0 then
    Exit('');
  Secs := AMs div 1000;
  Tenths := (AMs mod 1000) div 100;
  if Secs < 60 then
    Result := IntToStr(Secs) + '.' + IntToStr(Tenths) + 's'
  else
  begin
    Mins := Secs div 60;
    Rem := Secs mod 60;
    Result := IntToStr(Mins) + 'm' + IntToStr(Rem) + 's';
  end;
end;

{ K68：思考块折叠摘要行（替换通用 '… N more'）——grok collapsed 头行锚。
  有时长 '… Thought for X.Xs（Enter 展开）'；无时长回退 '… Thought'
  （防伪值纪律：测不到的时长不显示） }
function ThinkFoldSummaryText(const ABlock: TScrollbackBlock): string;
var
  LDur: string;
begin
  LDur := TuiThoughtDurationText(ABlock.ThinkMs);
  if LDur <> '' then
    Result := '… Thought for ' + LDur + '（Enter 展开）'
  else
    Result := '… Thought（Enter 展开）';
end;

{ 连续块区间的逻辑行总数（[ABlockFrom, ABlockFrom+ACount) 内 Lines 数） }
function LBlockLineCount(const ABlocks: array of TScrollbackBlock;
  ABlockFrom, ACount: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := ABlockFrom to ABlockFrom + ACount - 1 do
    if (I >= 0) and (I < System.Length(ABlocks)) then
      Inc(Result, System.Length(ABlocks[I].Lines));
end;

{ 给渲染行加选区反色区间：逐字符（grapheme）按列判断选中。
  AColBase = 逻辑行内列基准（wrap 段号 × FWrapWidth）；[AByteFrom, AByteFrom+AByteLen)
  为渲染行对应字节区间。列粒度：字符起点列选中即整字符反色。 }
procedure AddSelRunsToLine(const AChars: AnsiString; AColBase, AByteFrom,
  AByteLen: Integer; AGlobalLine: Integer;
  const ASel: TTextSelection; var AView: TScrollbackViewLine);
var
  LI, LCol, LRunFrom: Integer;
  LGR: TGraphemeResult;
  LIn: Boolean;
  LRun: TScrollbackSelRun;
begin
  if not ASel.Active then
    Exit;
  if AByteLen <= 0 then
    Exit;
  LCol := AColBase;
  LI := AByteFrom;
  LRunFrom := -1;
  LIn := False;
  while LI < AByteFrom + AByteLen do
  begin
    LGR := GraphemeNext(PByte(AChars) + LI, System.Length(AChars) - LI);
    if LGR.ByteLen <= 0 then
      LGR.ByteLen := 1;
    if SelContains(ASel, PositionMake(LCol, AGlobalLine)) then
    begin
      if not LIn then
      begin
        LRunFrom := LCol;
        LIn := True;
      end;
    end
    else if LIn then
    begin
      LRun.ColFrom := LRunFrom;
      LRun.ColTo := LCol;
      SetLength(AView.SelRuns, System.Length(AView.SelRuns) + 1);
      AView.SelRuns[High(AView.SelRuns)] := LRun;
      LIn := False;
    end;
    Inc(LCol, LGR.Width);
    Inc(LI, LGR.ByteLen);
  end;
  if LIn then
  begin
    LRun.ColFrom := LRunFrom;
    LRun.ColTo := LCol;
    SetLength(AView.SelRuns, System.Length(AView.SelRuns) + 1);
    AView.SelRuns[High(AView.SelRuns)] := LRun;
  end;
end;

function Min2(const A, B: Integer): Integer;
begin
  if A < B then Result := A else Result := B;
end;

{ 行是否 NoWrap（LineHints 与 Lines 平行；越界 = 可 wrap） }
function NoWrapAt(const ABlock: TScrollbackBlock; ALine: Integer): Boolean;
begin
  Result := (ALine >= 0) and (ALine < System.Length(ABlock.LineHints)) and
    (ABlock.LineHints[ALine] = blhNoWrap);
end;

{ 从 AStart 起、宽度 ≤ AWidth 的片段字节长（不拆 grapheme） }
function SliceByWidth(const AStr: PAnsiChar; ALen: Integer;
  AStart: Integer; AWidth: Integer): Integer;
var
  LCol, LI: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  if AStart >= ALen then
    Exit;
  LCol := 0;
  LI := AStart;
  while LI < ALen do
  begin
    LGR := GraphemeNext(PByte(AStr) + LI, ALen - LI);
    if (LGR.ByteLen <= 0) or (LGR.ByteLen > ALen - LI) then
      Inc(LI);
    if (LCol > 0) and (LCol + LGR.Width > AWidth) then
      Break;
    Inc(LCol, LGR.Width);
    Inc(LI, LGR.ByteLen);
    Result := LI - AStart;
  end;
end;

{ 逻辑行按显示宽度 wrap 的渲染行数（空行 = 1 行；ANoWrap → 恒 1 段） }
function WrappedRowCount(const ALine: TAnsiLine; AWidth: Integer;
  ANoWrap: Boolean): Integer;
var
  LPos, LLen, LSeg: Integer;
begin
  Result := 0;
  if ANoWrap then
    Exit(1);
  if AWidth <= 0 then
    AWidth := kDefaultWrapWidth;
  LLen := System.Length(ALine.Chars);
  if LLen = 0 then
    Exit(1);
  LPos := 0;
  while LPos < LLen do
  begin
    LSeg := SliceByWidth(PAnsiChar(ALine.Chars), LLen, LPos, AWidth);
    if LSeg <= 0 then
      LSeg := 1;
    Inc(Result);
    Inc(LPos, LSeg);
  end;
end;

{ 块折叠上限（VIEWS.md §2.2 折叠列）：file_* 恒 1（头行）；thinking 恒 2；
  sbToolResult 按选项统一阈值（VIEWS.md diff/tool 同列 >8 行折叠，
  diff 染色由 blockrender 分发，折叠不区分——HasDiffMarkers 仅渲染层有效）；
  其余 0 = 不折叠。
  K68：thinking 判定走纯 IsThink 标记——K67 起粗体头提取让 Title 承载
  内容标题（回退值仍叫 'thinking'），字面判定既漏折有标题块又会误折
  混文本块（投影对混块置 IsThink=False） }
function FoldLimitFor(const ABlock: TScrollbackBlock;
  const AFold: TScrollbackFoldOptions): Integer;
begin
  case ABlock.Kind of
    sbToolCall:
      if (ABlock.Title = 'write') or (ABlock.Title = 'edit') or
        (ABlock.Title = 'read') then
        Exit(1);
    sbAgent:
      if ABlock.IsThink then
        Exit(2);
    sbToolResult:
      Exit(AFold.ToolResultRows);
  end;
  Result := 0;
end;

{ diff 内容特征：任一逻辑行以 --- / +++ / @@ 开头（VIEWS.md §2.3） }
function HasDiffMarkers(const ABlock: TScrollbackBlock): Boolean;
var
  I: Integer;
  LLine: string;
begin
  for I := 0 to System.Length(ABlock.Lines) - 1 do
  begin
    LLine := ABlock.Lines[I].Chars;
    if (System.Copy(LLine, 1, 3) = '---') or
      (System.Copy(LLine, 1, 3) = '+++') or
      (System.Copy(LLine, 1, 2) = '@@') then
      Exit(True);
  end;
  Result := False;
end;

{ 首段行特征加工（VIEWS.md §2.2）：
  thinking 块首行前置 '··· '（未带时）；file_* 块头行替换为 '✎ write'/'✎ edit'/'▸ read'。 }
procedure DecorateFirstSegment(const ABlock: TScrollbackBlock;
  var AView: TScrollbackViewLine);
begin
  case ABlock.Kind of
    sbAgent:
      if ABlock.IsThink then
        if System.Copy(AView.Text, 1, 3) <> '···' then
          AView.Text := '··· ' + AView.Text;
    sbToolCall:
      if (ABlock.Title = 'write') or (ABlock.Title = 'edit') then
        AView.Text := '✎ ' + ABlock.Title
      else if ABlock.Title = 'read' then
        AView.Text := '▸ read';
  end;
end;

{ 文本按 \n 拆逻辑行（去行尾 \r）；append 到 ALines 末尾。
  容量按 2× 增长，避免每行 SetLength 的 O(n²)。 }
procedure SplitIntoLines(const AText: string; var ALines: TAnsiLineArray);
var
  P, Q: Integer;
  LSeg: string;
  LCount, LCap: Integer;
begin
  LCount := System.Length(ALines);
  LCap := LCount;
  P := 1;
  while P <= System.Length(AText) do
  begin
    Q := P;
    while (Q <= System.Length(AText)) and (AText[Q] <> #10) do
      Inc(Q);
    LSeg := System.Copy(AText, P, Q - P);
    if (System.Length(LSeg) > 0) and (LSeg[System.Length(LSeg)] = #13) then
      System.Delete(LSeg, System.Length(LSeg), 1);
    if LCount >= LCap then
    begin
      LCap := LCap * 2 + 16;
      System.SetLength(ALines, LCap);
    end;
    ALines[LCount].Chars := LSeg;
    Inc(LCount);
    P := Q + 1;
  end;
  if LCount = 0 then
  begin
    System.SetLength(ALines, 1);
    ALines[0].Chars := '';
  end
  else
    System.SetLength(ALines, LCount);
end;

{ 刀 38 render_mermaid 设置解析：canonical 词 'auto'/'on'/'off' 精确匹配
  （对齐 grok RenderMermaid::from_canonical——大小写/未知/空 → None → 默认）；
  非法回退 rmAuto（fail-safe 默认，不猜值）。 }
function ParseRenderMermaid(const AValue: string): TRenderMermaid;
begin
  if AValue = 'on' then
    Result := rmOn
  else if AValue = 'off' then
    Result := rmOff
  else
    Result := rmAuto;  { 'auto' 或任何未知 → 默认 }
end;

function RenderMermaidToStr(AMode: TRenderMermaid): string;
begin
  case AMode of
    rmOn: Result := 'on';
    rmOff: Result := 'off';
  else
    Result := 'auto';
  end;
end;

function TuiShowMermaidAfford(AMode: TRenderMermaid): Boolean;
begin
  Result := AMode <> rmOff;  { auto/on → Affordances；off → SourceOnly }
end;

{ mermaid 围栏投影渲染（消息 → 块时）：` ```mermaid ... ``` ` 闭合区间替换
  为 TuiMermaidRender 产物（含 fence 行；art 行标 blhNoWrap），区间外行原文。
  未闭合围栏 / 渲染失败回落（art.OK=False）均保留原文。行数可变化；
  返回 True = 曾替换（调用方需重算 RowCount）。与 blockrender 的 mermaid
  SubKind 探测一致（同源内容特征：```mermaid 起始行）。
  刀 38：投影源 = RawLines（首次投影时保留的原始行）优先——设置变更重投影
  必须从原始行重建（Lines 已被 art 替换，fence 行不在其中）；AShowAfford
  控制 affordance 行显隐（render_mermaid off = 纯 art）。 }
function ApplyMermaidFences(var ABlock: TScrollbackBlock;
  AShowAfford: Boolean;
  const AFoldKeys: array of string): Boolean;
const
  kOpenFence = '```mermaid';
  kCloseFence = '```';
  { 刀 37 affordance 行（锚 grok mermaid_content.rs：◇ mermaid 标签 + gap 3
    + [Copy Source]；无 PNG 管道 → 不渲染 Open Image / Copy Image Path） }
  kAffordRow = '◇ mermaid   [Copy Source]';
  { 刀 47：整图折叠摘要行（◇ mermaid 标签 + ▸ N 行；标签区与 affordance
    行同宽 12 列——TuiMermaidAffordIndexOf 标签区命中折叠切换，与
    kMermaidButtonCol 同源；N = 隐藏的 art 行数） }
  kFoldSummaryPrefix = '◇ mermaid   ▸ ';
var
  I, J, K: Integer;
  LN: Integer;
  LLn: string;
  LStart: Integer;
  LSrc: string;
  LArt: TMermaidArt;
  LNewLines: array of TAnsiLine;
  LNewHints: array of TBlockLineHint;
  LAffords: array of TMermaidAffordance;
  LAffN: Integer;
  LNodeHits: array of TMermaidNodeHit;
  LNodeN: Integer;
  LFolded: Boolean;
  LSrcLines: TAnsiLineArray;
begin
  Result := False;
  LAffN := 0;
  LAffords := nil;
  LNodeN := 0;
  LNodeHits := nil;
  if System.Length(ABlock.RawLines) > 0 then
    LSrcLines := ABlock.RawLines   { 已投影过：从原始重建（幂等） }
  else
    LSrcLines := ABlock.Lines;
  if System.Length(LSrcLines) = 0 then
    Exit;
  { LineHints 长度同步（nil → 全 blhNormal） }
  if System.Length(ABlock.LineHints) <> System.Length(ABlock.Lines) then
  begin
    System.SetLength(ABlock.LineHints, System.Length(ABlock.Lines));
    for I := 0 to System.Length(ABlock.LineHints) - 1 do
      ABlock.LineHints[I] := blhNormal;
  end;
  LNewLines := nil;
  LNewHints := nil;
  LN := 0;
  I := 0;
  while I < System.Length(LSrcLines) do
  begin
    LLn := Trim(LSrcLines[I].Chars);
    if System.Copy(LLn, 1, System.Length(kOpenFence)) = kOpenFence then
    begin
      LStart := I;
      J := I + 1;
      while (J < System.Length(LSrcLines)) and
        (Trim(LSrcLines[J].Chars) <> kCloseFence) do
        Inc(J);
      if J < System.Length(LSrcLines) then
      begin
        { 闭合：源 = 区间 [LStart+1..J-1] 行拼接（不含 fence 行） }
        LSrc := '';
        for K := LStart + 1 to J - 1 do
          LSrc := LSrc + LSrcLines[K].Chars + #10;
        LArt := TuiMermaidRender(LSrc);
        { 刀 47：该图源 ∈ 折叠 key 集且确有 art 行 → 折叠为摘要行
          （标签区命中可再展开；空 art 无图可折） }
        LFolded := False;
        if System.Length(LArt.Rows) > 0 then
          for K := 0 to System.Length(AFoldKeys) - 1 do
            if AFoldKeys[K] = LSrc then
            begin
              LFolded := True;
              Break;
            end;
        if LFolded then
        begin
          if System.Length(LNewLines) < LN + 2 then
            System.SetLength(LNewLines, LN + 17);
          if System.Length(LNewHints) < LN + 2 then
            System.SetLength(LNewHints, LN + 17);
          LNewLines[LN].Chars := kFoldSummaryPrefix +
            IntToStr(System.Length(LArt.Rows)) + ' 行';
          LNewHints[LN] := blhNoWrap;
          Inc(LN);
        end
        else
        begin
          if System.Length(LNewLines) < LN + System.Length(LArt.Rows) + 1 then
            System.SetLength(LNewLines,
              LN + System.Length(LArt.Rows) + 17);
          if System.Length(LNewHints) < LN + System.Length(LArt.Rows) + 1 then
            System.SetLength(LNewHints,
              LN + System.Length(LArt.Rows) + 17);
          for K := 0 to System.Length(LArt.Rows) - 1 do
          begin
            LNewLines[LN].Chars := LArt.Rows[K];
            LNewHints[LN] := blhNoWrap;
            Inc(LN);
          end;
          { 节点命中 span 投影（折叠 → 无 art 无命中） }
          if LNodeN + System.Length(LArt.NodeHits) >
            System.Length(LNodeHits) then
            System.SetLength(LNodeHits,
              LNodeN + System.Length(LArt.NodeHits) + 16);
          for K := 0 to System.Length(LArt.NodeHits) - 1 do
          begin
            LNodeHits[LNodeN] := LArt.NodeHits[K];
            Inc(LNodeN);
          end;
        end;
        if (System.Length(LArt.Rows) > 0) and AShowAfford then
        begin
          { affordance 行：art/摘要行后；携带 clean 源码供单击复制
            （刀 38：render_mermaid off 时省略 → 纯 art，MermaidAffords 空，
            单击路由自然失效；刀 47：折叠态保留——[Copy Source] 恒可用，
            标签区 = 折叠切换） }
          LNewLines[LN].Chars := kAffordRow;
          LNewHints[LN] := blhNoWrap;
          if System.Length(LAffords) < LAffN + 1 then
            System.SetLength(LAffords, LAffN + 4);
          LAffords[LAffN].Row := LN;
          LAffords[LAffN].Source := LSrc;
          Inc(LAffN);
          Inc(LN);
        end;
        Result := True;
        I := J + 1;
        Continue;
      end;
      { 未闭合：随原文流继续（不吞 fence 行） }
    end;
    if System.Length(LNewLines) < LN + 1 then
      System.SetLength(LNewLines, LN + 17);
    if System.Length(LNewHints) < LN + 1 then
      System.SetLength(LNewHints, LN + 17);
    LNewLines[LN] := LSrcLines[I];
    LNewHints[LN] := blhNormal;
    Inc(LN);
    Inc(I);
  end;
  if Result then
  begin
    System.SetLength(LNewLines, LN);
    System.SetLength(LNewHints, LN);
    if System.Length(ABlock.RawLines) = 0 then
      ABlock.RawLines := ABlock.Lines;  { 首次投影：保留投影前原始行（重投影源） }
    ABlock.Lines := LNewLines;
    ABlock.LineHints := LNewHints;
  end;
  if LAffN > 0 then
  begin
    System.SetLength(LAffords, LAffN);
    ABlock.MermaidAffords := LAffords;
  end
  else
    ABlock.MermaidAffords := nil;  { 刀 38：off 重投影清空，防残留命中 }
  if LNodeN > 0 then
  begin
    System.SetLength(LNodeHits, LNodeN);
    ABlock.MermaidNodeHits := LNodeHits;
  end
  else
    ABlock.MermaidNodeHits := nil;  { 刀 47：折叠/无 art → 清空，命中自然失效 }
end;

{ 刀 37 命中测试：块内逻辑行/列 → mermaid affordance 下标（-1 无）。
  行 = affordance 行且列落在 [Copy Source] 按钮跨度内。ACol 是显示列
  （'◇' 3 字节显示 1 列——字节 Pos 与显示列错位，命中必须按显示列）；
  按钮起始列 = StringDisplayWidth('◇ mermaid   ') = 9 + gap 3 = 12。
  决策纯函数：session 单击分发与门测共用。 }
function TuiMermaidAffordHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  if System.Length(ABlock.MermaidAffords) = 0 then
    Exit;
  if (ARow < 0) or (ARow >= System.Length(ABlock.Lines)) then
    Exit;
  for I := 0 to System.Length(ABlock.MermaidAffords) - 1 do
    if ABlock.MermaidAffords[I].Row = ARow then
    begin
      if (ACol >= kMermaidButtonCol) and
         (ACol < kMermaidButtonCol + System.Length(kMermaidButtonText)) then
        Result := I;
      Exit;
    end;
end;

{ 刀 47：affordance 行下标（行匹配即真，列无关）。标签区（[0,
  kMermaidButtonCol)）与按钮区（按钮跨度）区分用——单击分发：按钮 → 复制
  源码；标签区 → 折叠切换。决策纯函数，与 TuiMermaidAffordHit 同源。 }
function TuiMermaidAffordIndexOf(const ABlock: TScrollbackBlock;
  ARow: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  if System.Length(ABlock.MermaidAffords) = 0 then
    Exit;
  if (ARow < 0) or (ARow >= System.Length(ABlock.Lines)) then
    Exit;
  for I := 0 to System.Length(ABlock.MermaidAffords) - 1 do
    if ABlock.MermaidAffords[I].Row = ARow then
      Exit(I);
end;

{ 刀 47：节点命中 span 下标（行 + 列区间 [ColFrom, ColTo)；-1 = 未命中）。
  与 TuiMermaidAffordHit 同列（显示列判定）；点击复制 / hover 高亮共用。
  折叠/off 时 MermaidNodeHits 清空 → 恒 miss。 }
function TuiMermaidNodeHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  if System.Length(ABlock.MermaidNodeHits) = 0 then
    Exit;
  if (ARow < 0) or (ARow >= System.Length(ABlock.Lines)) then
    Exit;
  for I := 0 to System.Length(ABlock.MermaidNodeHits) - 1 do
    if (ABlock.MermaidNodeHits[I].Row = ARow) and
      (ACol >= ABlock.MermaidNodeHits[I].ColFrom) and
      (ACol < ABlock.MermaidNodeHits[I].ColTo) then
      Exit(I);
end;

{ 刀 39 行判定：MermaidAffords 里有 Row = ARow 即真（列无关——交互性由
  TuiMermaidAffordHit 定）。off 模式 affordance 清空 → 恒 False。 }
function TuiIsMermaidAffordRow(const ABlock: TScrollbackBlock;
  ARow: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  if System.Length(ABlock.MermaidAffords) = 0 then
    Exit;
  for I := 0 to System.Length(ABlock.MermaidAffords) - 1 do
    if ABlock.MermaidAffords[I].Row = ARow then
      Exit(True);
end;

{ ── TScrollbackLayout ── }

procedure TScrollbackLayout.Init(AWrapWidth: Integer);
begin
  FWrapWidth := AWrapWidth;
  FTotalRows := 0;
  System.SetLength(FBlockRowOffsets, 1);
  FBlockRowOffsets[0] := 0;
end;

procedure TScrollbackLayout.RecomputeBlockRow(var ABlocks: array of TScrollbackBlock; AIndex: Integer);
var
  I, LAcc: Integer;
begin
  System.SetLength(ABlocks[AIndex].RowOffsets,
    System.Length(ABlocks[AIndex].Lines) + 1);
  LAcc := 0;
  ABLocks[AIndex].RowOffsets[0] := 0;
  for I := 0 to System.Length(ABlocks[AIndex].Lines) - 1 do
  begin
    Inc(LAcc, WrappedRowCount(ABlocks[AIndex].Lines[I], FWrapWidth,
      NoWrapAt(ABlocks[AIndex], I)));
    ABLocks[AIndex].RowOffsets[I + 1] := LAcc;
  end;
  ABLocks[AIndex].RowCount := LAcc;
end;

procedure TScrollbackLayout.RecomputeAll(var ABlocks: array of TScrollbackBlock);
var
  I: Integer;
begin
  FTotalRows := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
  begin
    RecomputeBlockRow(ABlocks, I);
    Inc(FTotalRows, ABlocks[I].RowCount);
  end;
  System.SetLength(FBlockRowOffsets, System.Length(ABlocks) + 1);
  FBlockRowOffsets[0] := 0;
  for I := 0 to System.Length(ABlocks) - 1 do
    FBlockRowOffsets[I + 1] := FBlockRowOffsets[I] + ABlocks[I].RowCount;
end;

function TScrollbackLayout.FindBlockForRow(AViewRow0: Int64;
  const ABlocks: array of TScrollbackBlock; out ABlock, AWithinRow: Integer): Boolean;
var
  LLo, LHi, LMid: Integer;
begin
  Result := False;
  if System.Length(ABlocks) = 0 then
    Exit;
  if AViewRow0 < 0 then
  begin
    ABlock := 0;
    AWithinRow := 0;
    Result := True;
    Exit;
  end;
  if AViewRow0 >= FTotalRows then
  begin
    ABlock := System.Length(ABlocks) - 1;
    AWithinRow := ABlocks[ABlock].RowCount;
    Result := True;
    Exit;
  end;
  LLo := 0;
  LHi := System.Length(ABlocks) - 1;
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    if FBlockRowOffsets[LMid] <= AViewRow0 then
    begin
      if (LMid = System.Length(ABlocks) - 1) or (FBlockRowOffsets[LMid + 1] > AViewRow0) then
      begin
        ABlock := LMid;
        AWithinRow := Integer(AViewRow0 - FBlockRowOffsets[LMid]);
        Result := True;
        Exit;
      end;
      LLo := LMid + 1;
    end else
      LHi := LMid - 1;
  end;
end;

function TScrollbackLayout.BlockStartRow(ABlockIndex: Integer; ATotalRows: Int64; ABlockCount: Integer): Int64;
begin
  if ABlockIndex <= 0 then
    Exit(0);
  if ABlockIndex >= ABlockCount then
    Exit(ATotalRows);
  if (ABlockIndex >= 0) and (ABlockIndex < System.Length(FBlockRowOffsets)) then
    Result := FBlockRowOffsets[ABlockIndex]
  else
    Result := ATotalRows;
end;

procedure TScrollbackLayout.IncTotal(AAdded: Int64);
begin
  Inc(FTotalRows, AAdded);
end;

procedure TScrollbackLayout.ShiftOffsets(ALBlock: Integer; const ABlocks: array of TScrollbackBlock);
var
  I: Integer;
begin
  if System.Length(FBlockRowOffsets) <> System.Length(ABlocks) + 1 then
    System.SetLength(FBlockRowOffsets, System.Length(ABlocks) + 1);
  for I := ALBlock + 1 to System.Length(ABlocks) do
    FBlockRowOffsets[I] := FBlockRowOffsets[I - 1] + ABlocks[I - 1].RowCount;
end;

{ ── TScrollbackMermaidFacade ── }

procedure TScrollbackMermaidFacade.Init;
begin
  FRenderMermaid := rmAuto;
  FFoldKeys := nil;
end;

function TScrollbackMermaidFacade.ShowAfford: Boolean;
begin
  Result := FRenderMermaid <> rmOff;
end;

function TScrollbackMermaidFacade.RenderMermaid: TRenderMermaid;
begin
  Result := FRenderMermaid;
end;

function TScrollbackMermaidFacade.SameKeys(const AKeys: array of string): Boolean;
var
  I: Integer;
begin
  if System.Length(FFoldKeys) <> System.Length(AKeys) then
    Exit(False);
  for I := 0 to System.Length(AKeys) - 1 do
    if FFoldKeys[I] <> AKeys[I] then
      Exit(False);
  Result := True;
end;

procedure TScrollbackMermaidFacade.AssignKeys(const AKeys: array of string);
var
  I: Integer;
  LTmp: array of string;
begin
  System.SetLength(LTmp, System.Length(AKeys));
  for I := 0 to System.Length(AKeys) - 1 do
    LTmp[I] := AKeys[I];
  FFoldKeys := LTmp; // 原子替换，异常时旧值不动，无半拷贝残留
end;

procedure TScrollbackMermaidFacade.ReprojectAll(var ABlocks: array of TScrollbackBlock);
var
  I: Integer;
begin
  for I := 0 to System.Length(ABlocks) - 1 do
    ApplyMermaidFences(ABlocks[I], ShowAfford, FFoldKeys);
end;

{ ── TScrollbackViewportFacade：视口/选区/折叠（虚拟化核心：只产视口行） ── }
class function TScrollbackViewportFacade.Build(AViewRow0: Int64; AHeight: Integer;
  const ABlocks: array of TScrollbackBlock;
  const ALayout: TScrollbackLayout;
  const AFold: TScrollbackFoldOptions;
  out ALines: array of TScrollbackViewLine;
  const ASelection: TTextSelection): Integer;
var
  LBlock, LWithin: Integer;
  LRowsLeft: Integer;
  LRow: Integer;
  LPos, LLen, LSeg: Integer;
  LRowOff: Integer;
  LMaxRows: Integer;
  LGroupRun: Integer;
  LGroupSkip: Integer;
  LRemainBlock: Int64;
  LSpanIdx: Integer;
  LFoldThis: Boolean;
  LFoldLimit: Integer;
  LBlockLineAcc: Integer;
  LSegIdx: Integer;
  LWrapWidth: Integer;
  function LocFindBlock(ARow0: Int64; out AB, AW: Integer): Boolean;
  begin
    Result := ALayout.FindBlockForRow(ARow0, ABlocks, AB, AW);
  end;
begin
  Result := 0;
  if AHeight <= 0 then
    Exit;
  LWrapWidth := ALayout.WrapWidth;
  if not LocFindBlock(AViewRow0, LBlock, LWithin) then
    Exit;
  LRowsLeft := AHeight;
  LGroupRun := 0;
  LGroupSkip := 0;
  LBlockLineAcc := 0;
  while (LBlock < System.Length(ABlocks)) and (LRowsLeft > 0) do
  begin
    LSpanIdx := 0;
    while (LSpanIdx < System.Length(AFold.TreeSpans)) and
      (AFold.TreeSpans[LSpanIdx].BlockTo < LBlock) do
      Inc(LSpanIdx);
    if (LSpanIdx < System.Length(AFold.TreeSpans)) and
      (LBlock >= AFold.TreeSpans[LSpanIdx].BlockFrom) and
      (LBlock <= AFold.TreeSpans[LSpanIdx].BlockTo) and
      not AFold.IsExpanded(LBlock) then
    begin
      LRemainBlock := AFold.TreeSpans[LSpanIdx].BlockTo - LBlock + 1;
      if LWithin = 0 then
      begin
        if (LRowsLeft > 0) and (Result < System.Length(ALines)) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := AFold.TreeSpans[LSpanIdx].Summary;
          ALines[Result].Hint := blhDim;
          ALines[Result].LogicalLine := -1;
          ALines[Result].SegIdx := 0;
          Inc(Result);
          Dec(LRowsLeft);
        end;
        LBlockLineAcc := LBlockLineAcc +
          LBlockLineCount(ABlocks, LBlock, LRemainBlock);
        Inc(LBlock, LRemainBlock);
      end
      else
      begin
        LBlockLineAcc := LBlockLineAcc +
          LBlockLineCount(ABlocks, LBlock, LRemainBlock);
        Inc(LBlock, LRemainBlock);
      end;
      LWithin := 0;
      Continue;
    end;
    LGroupSkip := 0;
    if (AFold.GroupMax > 0) and (LWithin = 0) and
      (ABlocks[LBlock].Kind = sbToolResult) and
      not AFold.IsExpanded(LBlock) then
    begin
      if ABlocks[LBlock].RowCount > 0 then
      begin
        if LGroupRun < AFold.GroupMax then
          Inc(LGroupRun)
        else
        begin
          LRemainBlock := 1;
          while (LBlock + LRemainBlock < System.Length(ABlocks)) and
            (ABlocks[LBlock + LRemainBlock].Kind = sbToolResult) and
            not AFold.IsExpanded(LBlock + LRemainBlock) do
            Inc(LRemainBlock);
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := '▸ ' + IntToStr(LRemainBlock) + ' more（Enter 展开）';
          end;
          Inc(Result);
          Dec(LRowsLeft);
          Inc(LBlock, LRemainBlock);
          LBlockLineAcc := LBlockLineAcc + LBlockLineCount(ABlocks,
            LBlock - LRemainBlock, LRemainBlock);
          Continue;
        end;
      end;
    end
    else if (LGroupRun > 0) and (ABlocks[LBlock].Kind <> sbToolResult) then
      LGroupRun := 0;
    LMaxRows := 0;
    LFoldLimit := 0;
    LFoldThis := False;
    if (not AFold.IsExpanded(LBlock)) and
      (FoldLimitFor(ABlocks[LBlock], AFold) > 0) and
      (ABlocks[LBlock].RowCount > FoldLimitFor(ABlocks[LBlock], AFold)) then
    begin
      LFoldLimit := FoldLimitFor(ABlocks[LBlock], AFold);
      LMaxRows := LFoldLimit;
      LFoldThis := True;
    end;
    LRowOff := 0;
    LRow := System.Length(ABlocks[LBlock].Lines) - 1;
    while LRowOff < LRow do
    begin
      LSeg := (LRowOff + LRow) div 2;
      if ABlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
        LRowOff := LSeg + 1
      else
        LRow := LSeg;
    end;
    LRow := LRowOff;
    LWithin := 0;
    while (LRow < System.Length(ABlocks[LBlock].Lines)) and (LRowsLeft > 0) do
    begin
      LPos := 0;
      LLen := System.Length(ABlocks[LBlock].Lines[LRow].Chars);
      if LLen = 0 then
      begin
        if Result < System.Length(ALines) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := '';
          ALines[Result].Hint := blhNormal;
          ALines[Result].LogicalLine := LRow;
          ALines[Result].SegIdx := 0;
          AddSelRunsToLine(ABlocks[LBlock].Lines[LRow].Chars, 0, 0, 0,
            LBlockLineAcc + LRow, ASelection, ALines[Result]);
        end;
        Inc(Result);
        Dec(LRowsLeft);
        if LMaxRows > 0 then
          Dec(LMaxRows);
      end
      else
      begin
        LSegIdx := 0;
        while (LRowsLeft > 0) and (LPos < LLen) do
        begin
          if NoWrapAt(ABlocks[LBlock], LRow) then
            LSeg := LLen - LPos
          else
            LSeg := SliceByWidth(PAnsiChar(ABlocks[LBlock].Lines[LRow].Chars),
              LLen, LPos, LWrapWidth);
          if LSeg <= 0 then
            LSeg := 1;
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := System.Copy(
              ABlocks[LBlock].Lines[LRow].Chars, LPos + 1, LSeg);
            ALines[Result].Hint := blhNormal;
            ALines[Result].LogicalLine := LRow;
            ALines[Result].SegIdx := LSegIdx;
            if (LSegIdx = 0) and (LRow = 0) then
              DecorateFirstSegment(ABlocks[LBlock], ALines[Result]);
            AddSelRunsToLine(ABlocks[LBlock].Lines[LRow].Chars,
              LSegIdx * LWrapWidth, LPos, LSeg, LBlockLineAcc + LRow,
              ASelection, ALines[Result]);
            Inc(LSegIdx);
          end;
          Inc(Result);
          Inc(LPos, LSeg);
          Dec(LRowsLeft);
          if LMaxRows > 0 then
            Dec(LMaxRows);
        end;
      end;
      Inc(LRow);
      if LFoldThis and (LMaxRows = 0) then
      begin
        if (LRowsLeft > 0) and (Result < System.Length(ALines)) then
        begin
          ALines[Result].BlockIndex := LBlock;
          if ABlocks[LBlock].IsThink then
            ALines[Result].Text := ThinkFoldSummaryText(ABlocks[LBlock])
          else
            ALines[Result].Text := '… ' +
              IntToStr(ABlocks[LBlock].RowCount - LFoldLimit) +
              ' more（Enter 展开）';
          ALines[Result].Hint := blhDim;
          ALines[Result].LogicalLine := -1;
          ALines[Result].SegIdx := 0;
          Inc(Result);
          Dec(LRowsLeft);
        end;
        Break;
      end;
    end;
    LBlockLineAcc := LBlockLineAcc + System.Length(ABlocks[LBlock].Lines);
    Inc(LBlock);
  end;
end;

{ TScrollbackModel }

constructor TScrollbackModel.Create;
begin
  inherited Create;
  FLayout.Init(kDefaultWrapWidth);
  FMermaid.Init;
end;

constructor TScrollbackModel.Create(const ASnap: TSessionSnapshot);
begin
  Create;
  ProjectSnapshot(ASnap);
end;

destructor TScrollbackModel.Destroy;
begin
  inherited Destroy;
end;

procedure TScrollbackModel.SetWrapWidth(AWidth: Integer);
begin
  if AWidth <= 0 then
    AWidth := kDefaultWrapWidth;
  if AWidth = FLayout.WrapWidth then
    Exit;
  FLayout.WrapWidth := AWidth;
  RecomputeTotal;
end;

{ 刀 38：render_mermaid 设置变更 → 已投影 mermaid 块按新设置重投影。
  重投影源 = RawLines（首次投影时保留的原始行；fence 行只在原始），
  ApplyMermaidFences 幂等（auto→auto 输出不变）。off 清 MermaidAffords →
  TuiMermaidAffordHit 恒 miss，单击路由随视觉一并失效。 }
procedure TScrollbackModel.SetRenderMermaid(AMode: TRenderMermaid);
begin
  if AMode = FMermaid.RenderMermaid then
    Exit;
  FMermaid.FRenderMermaid := AMode;
  FMermaid.ReprojectAll(FBlocks);
  RecomputeTotal;
end;

function TScrollbackModel.RenderMermaid: TRenderMermaid;
begin
  Result := FMermaid.RenderMermaid;
end;

{ 刀 47：折叠 key 集变更 → 已投影 mermaid 块按新 key 重投影（幂等；
  折叠 → art 换摘要行 + NodeHits 清空，展开恢复）。与 SetRenderMermaid
  同管线（全块重投影，成本一致——图小，接受）。
  性能：零拷贝复用证据——单次 SetLength 预分配 + 内容比对去重算：
  若 key 集与现存恒等则零重投影零重算（O(k) 比对，k=key数）；否则一次
  拷贝 O(k) + 全块重投影 O(n)，无逐 key SetLength+1 的 O(k²) 拷贝与
  无条件 O(n*m) 重算。异常路径：SetLength 失败抛异常，旧 FMermaidFoldKeys
  保持或已一次性替换，无半拷贝残留；RecomputeTotal 完整重建块前缀。 }
procedure TScrollbackModel.SetMermaidFoldKeys(const AKeys: array of string);
begin
  if FMermaid.SameKeys(AKeys) then
    Exit;
  FMermaid.AssignKeys(AKeys);
  FMermaid.ReprojectAll(FBlocks);
  RecomputeTotal;
end;

procedure TScrollbackModel.RecomputeBlockRow(ABlock: Integer);
begin
  FLayout.RecomputeBlockRow(FBlocks, ABlock);
end;

procedure TScrollbackModel.RecomputeTotal;
begin
  FLayout.RecomputeAll(FBlocks);
end;

{ 块分裂规则（与 ProjectMessage 一致）：user/system/tool → 1 块（空则 0）；
  assistant：tool_use 独立成块；text/thinking 按连续段合并、K73 起
  think↔text 种类切换即分段——空块不产生块（ProjectMessage 只 push 非空块） }
function MessageBlockCount(const AMsg: TMessage): Integer;
var
  I: Integer;
  LSegLines: Integer;
  LHaveRun: Boolean;
  LRunThink: Boolean;
begin
  case AMsg.Role of
    mrAssistant:
      begin
        Result := 0;
        LSegLines := 0;
        LHaveRun := False;
        LRunThink := False;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          case AMsg.Parts[I].Kind of
            pkToolUse:
              begin
                if LSegLines > 0 then
                  Inc(Result);              { tool_use 前的 agent 段 }
                LSegLines := 0;
                LHaveRun := False;
                Inc(Result);                { toolcall 块（1 行，非空） }
              end;
            pkText, pkThinking:
              begin
                { K73：种类切换即分段（含空 part——与投影 PushBlock 跳空一致） }
                if LHaveRun and
                  ((AMsg.Parts[I].Kind = pkThinking) <> LRunThink) then
                begin
                  if LSegLines > 0 then
                    Inc(Result);
                  LSegLines := 0;
                end;
                LHaveRun := True;
                LRunThink := AMsg.Parts[I].Kind = pkThinking;
                if AMsg.Parts[I].Text <> '' then
                  Inc(LSegLines);
              end;
            else
              ;
          end;
        if LSegLines > 0 then
          Inc(Result);
        { 全空消息（无文本无工具）→ 0 块；有 tool_use 时 Result ≥ 1 }
      end;
    else
      begin
        Result := 0;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          case AMsg.Parts[I].Kind of
            pkText, pkThinking:
              if AMsg.Parts[I].Text <> '' then
                Result := 1;
            pkImage:
              Result := 1;
            pkToolResult:
              Result := 1;
            else
              ;
          end;
      end;
  end;
end;

procedure ProjectMessage(const AMsg: TMessage; AWrapWidth: Integer;
  var ABlocks: array of TScrollbackBlock; var ACount: Integer;
  AShowAfford: Boolean;
  const AFoldKeys: array of string);
var
  I: Integer;
  LBlk: TScrollbackBlock;
  LMixed: Boolean;  { K68：当前块已并入文本部分（纯思考判定，重置随 LBlk） }
  LRunThink: Boolean;  { K73：当前 agent 段是否思考段（种类切换分块的依据） }

  procedure PushBlock;
  begin
    if System.Length(LBlk.Lines) = 0 then
      Exit;
    if ACount < System.Length(ABlocks) then
      ABlocks[ACount] := LBlk;
    Inc(ACount);
  end;

procedure PushImageBlock(const AImgRef: string; AKind: TScrollbackKind);
  var
    LImg: TScrollbackImage;
    LRow: Integer;
  begin
    PushBlock;
    LBlk := Default(TScrollbackBlock);
    LBlk.MessageId := AMsg.Id;
    LBlk.Kind := sbImage;
    LImg := Default(TScrollbackImage);
    LImg.Ref := AImgRef;
    if TuiImageFromDataUri(AImgRef, LImg.Meta.Mime, LImg.Bytes, LImg.Meta)
      and LImg.Meta.Valid then
    begin
      { 可直传（PNG 尺寸已知）：按 fit 占位列/行（锚 grok fit_image_to_cells） }
      TuiFitImageToCells(LImg.Meta.Width, LImg.Meta.Height,
        kTuiImageMaxCols, kTuiImageMaxRows, LImg.FitCols, LImg.FitRows);
      System.SetLength(LBlk.Lines, LImg.FitRows);
      for LRow := 0 to LImg.FitRows - 1 do
        LBlk.Lines[LRow].Chars := '';
    end
    else
    begin
      { 不可直传（非 PNG / 解析失败）：单行元数据降级块 }
      LImg.FitCols := 0;
      LImg.FitRows := 1;
      System.SetLength(LBlk.Lines, 1);
      LBlk.Lines[0].Chars := '';
    end;
    LBlk.Image := LImg;
    PushBlock;
    LBlk := Default(TScrollbackBlock);
    LBlk.MessageId := AMsg.Id;
    LBlk.Kind := AKind;
  end;

begin
  LBlk := Default(TScrollbackBlock);
  LBlk.MessageId := AMsg.Id;
  LMixed := False;
  LRunThink := False;
  case AMsg.Role of
    mrUser:
      begin
        LBlk.Kind := sbUser;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines)
          else if AMsg.Parts[I].Kind = pkImage then
            PushImageBlock(AMsg.Parts[I].ImageRef, sbUser);
      end;
    mrAssistant:
      begin
        LBlk.Kind := sbAgent;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolUse then
          begin
            { 工具调用独立块 }
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LMixed := False;
            LRunThink := False;
            LBlk.Kind := sbToolCall;
            LBlk.Title := AMsg.Parts[I].ToolUse.Name;
            System.SetLength(LBlk.Lines, 1);
            LBlk.Lines[0].Chars := '▶ ' + AMsg.Parts[I].ToolUse.Name;
            PushBlock;
            LBlk := Default(TScrollbackBlock);
            LBlk.MessageId := AMsg.Id;
            LMixed := False;
            LRunThink := False;
            LBlk.Kind := sbAgent;
          end
          else if AMsg.Parts[I].Kind in [pkText, pkThinking] then
          begin
            { K73：think↔text 种类切换即分块——三家对照 grok ThinkingBlock /
              codex ReasoningSummaryCell / opencode reasoning 均逐窗独立成块，
              交错流逐段时长才可折叠可见；纯思考块保持 IsThink 可折叠，答案
              居恒展开文本块（K68 折叠不吞正文语义保留）。PushBlock 跳空块，
              空 part 不产生空块 }
            if ((AMsg.Parts[I].Kind = pkThinking) <> LRunThink) then
            begin
              PushBlock;
              LBlk := Default(TScrollbackBlock);
              LBlk.MessageId := AMsg.Id;
              LMixed := False;
              LBlk.Kind := sbAgent;
              LRunThink := AMsg.Parts[I].Kind = pkThinking;
            end;
            { VIEWS.md §2.3：pkThinking part → 块 Title（K67：粗体头提取，
              回退 'thinking'；与流式尾同规则）；保持 sbAgent kind。
              K68：IsThink 标记只落在纯思考块；ThinkMs 取首个思考窗口 }
            if AMsg.Parts[I].Kind = pkThinking then
            begin
              LBlk.Title := StreamThinkHeader(AMsg.Parts[I].Text);
              if LBlk.Title = '' then
                LBlk.Title := 'thinking';
              if not LMixed then
              begin
                LBlk.IsThink := True;
                LBlk.ThinkMs := AMsg.Parts[I].DurationMs;
              end;
            end
            else
            begin
              LMixed := True;
              LBlk.IsThink := False;
            end;
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
          end
          else if AMsg.Parts[I].Kind = pkImage then
            PushImageBlock(AMsg.Parts[I].ImageRef, sbAgent);
        end;
      end;
    mrSystem:
      begin
        LBlk.Kind := sbSystem;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
          if AMsg.Parts[I].Kind = pkText then
            SplitIntoLines(AMsg.Parts[I].Text, LBlk.Lines);
      end;
    mrTool:
      begin
        { 工具输出：ANSI 语义解析（S3）→ 逻辑行 }
        LBlk.Kind := sbToolResult;
        for I := 0 to System.Length(AMsg.Parts) - 1 do
        begin
          if AMsg.Parts[I].Kind = pkToolResult then
          begin
            LBlk.Title := AMsg.Parts[I].ToolResult.Id;
            if AMsg.Parts[I].ToolResult.Ok then
              LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].ToolResult.Text,
                TStyle.Default, TAnsiParseOptions.Create)
            else
            begin
              LBlk.Kind := sbError;
              LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].ToolResult.Error,
                TStyle.Default, TAnsiParseOptions.Create);
            end;
          end
          else if AMsg.Parts[I].Kind = pkText then
            LBlk.Lines := ParseAnsiLines(AMsg.Parts[I].Text, TStyle.Default,
              TAnsiParseOptions.Create);
        end;
      end;
  end;
  ApplyMermaidFences(LBlk, AShowAfford, AFoldKeys);
  PushBlock;
end;

procedure TScrollbackModel.ProjectSnapshot(const ASnap: TSessionSnapshot);
var
  I, J, LCount, LAdded: Integer;
  LStreamAll: string;
begin
  FBlocks := nil;
  LCount := 0;
  for I := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    if LCount + 8 >= System.Length(FBlocks) then
      System.SetLength(FBlocks, LCount + 32);
    ProjectMessage(ASnap.Messages[I], FLayout.WrapWidth, FBlocks, LCount,
      FMermaid.ShowAfford, FMermaid.FoldKeys);
  end;
  { K65 流式尾块：turn 进行中的部分 assistant 文本（'▌' 光标尾）。
    哨兵 MessageId='__stream__'——定稿消息由快照投影自然取代 }
  if (FStreamTail <> '') or (FStreamThink <> '') then
  begin
    if LCount + 8 >= System.Length(FBlocks) then
      System.SetLength(FBlocks, LCount + 32);
    FBlocks[LCount] := Default(TScrollbackBlock);
    FBlocks[LCount].Kind := sbAgent;
    FBlocks[LCount].MessageId := '__stream__';
    { K66：thinking 段 Title 标识（K67：粗体头提取，回退 'thinking'——
      与定稿投影同规则）；think 行在前、空行分隔、答案行随后，'▌' 缀组合尾 }
    if FStreamThink <> '' then
    begin
      FBlocks[LCount].Title := StreamThinkHeader(FStreamThink);
      if FBlocks[LCount].Title = '' then
        FBlocks[LCount].Title := 'thinking';
      { K68：尾块 = 直播区，豁免折叠（光标/最新内容必须可见；
        折叠语义只作用于定稿历史块） }
    end;
    LStreamAll := FStreamThink;
    if (FStreamThink <> '') and (FStreamTail <> '') then
      LStreamAll := LStreamAll + #10#10;
    SplitIntoLines(LStreamAll + FStreamTail + '▌', FBlocks[LCount].Lines);
    System.SetLength(FBlocks[LCount].RowOffsets,
      System.Length(FBlocks[LCount].Lines) + 1);
    FBlocks[LCount].RowOffsets[0] := 0;
    LAdded := 0;
    for J := 0 to System.Length(FBlocks[LCount].Lines) - 1 do
    begin
      FBlocks[LCount].RowOffsets[J + 1] :=
        FBlocks[LCount].RowOffsets[J] +
        WrappedRowCount(FBlocks[LCount].Lines[J], FLayout.WrapWidth, False);
      Inc(LAdded, WrappedRowCount(FBlocks[LCount].Lines[J], FLayout.WrapWidth, False));
    end;
    FBlocks[LCount].RowCount := LAdded;
    Inc(LCount);
  end;
  System.SetLength(FBlocks, LCount);
  RecomputeTotal;
end;

{ K65/K66：存流式尾双通道；重投影时机由调用方（session 两路）驱动 }
procedure TScrollbackModel.SetStreamTail(const AThink, AText: string);
begin
  FStreamThink := AThink;
  FStreamTail := AText;
end;

procedure TScrollbackModel.AppendLines(AMessageId: string; const ALines: TAnsiLineArray);
var
  LBlock: Integer;
  I: Integer;
  LAdded: Integer;
begin
  if System.Length(ALines) = 0 then
    Exit;
  LBlock := System.Length(FBlocks) - 1;
  if (LBlock < 0) or (FBlocks[LBlock].MessageId <> AMessageId) then
  begin
    System.SetLength(FBlocks, System.Length(FBlocks) + 1);
    LBlock := System.Length(FBlocks) - 1;
    FBlocks[LBlock] := Default(TScrollbackBlock);
    FBlocks[LBlock].Kind := sbAgent;
    FBlocks[LBlock].MessageId := AMessageId;
    System.SetLength(FBlocks[LBlock].RowOffsets, 1);
    FBlocks[LBlock].RowOffsets[0] := 0;
  end;
  LAdded := 0;
  { 批量预分配：避免每行 SetLength 的 O(n) realloc 锯齿（与 SplitIntoLines 的 2× 策略对齐） }
  if System.Length(ALines) > 0 then
  begin
    I := System.Length(FBlocks[LBlock].Lines);
    System.SetLength(FBlocks[LBlock].Lines, I + System.Length(ALines));
    if System.Length(FBlocks[LBlock].RawLines) > 0 then
      System.SetLength(FBlocks[LBlock].RawLines, I + System.Length(ALines));
    System.SetLength(FBlocks[LBlock].LineHints, I + System.Length(ALines));
    for I := 0 to System.Length(ALines) - 1 do
    begin
      FBlocks[LBlock].Lines[System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + I] := ALines[I];
      if System.Length(FBlocks[LBlock].RawLines) > 0 then
        FBlocks[LBlock].RawLines[System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + I] := ALines[I];
      FBlocks[LBlock].LineHints[System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + I] := blhNormal;
      Inc(LAdded, WrappedRowCount(ALines[I], FLayout.WrapWidth, False));
    end;
  end;
  { mermaid 围栏闭合 → 投影替换（行数可变化）→ 全块重算 }
  if ApplyMermaidFences(FBlocks[LBlock], FMermaid.ShowAfford,
    FMermaid.FoldKeys) then
  begin
    RecomputeBlockRow(LBlock);
    RecomputeTotal;
    Exit;
  end;
  { 前缀和增量：SetLength 扩容后旧前缀和不变，只续填新段 }
  System.SetLength(FBlocks[LBlock].RowOffsets,
    System.Length(FBlocks[LBlock].Lines) + 1);
  for I := System.Length(FBlocks[LBlock].Lines) - System.Length(ALines) + 1 to
    System.Length(FBlocks[LBlock].Lines) do
    FBlocks[LBlock].RowOffsets[I] := FBlocks[LBlock].RowOffsets[I - 1] +
      WrappedRowCount(FBlocks[LBlock].Lines[I - 1], FLayout.WrapWidth,
        NoWrapAt(FBlocks[LBlock], I - 1));
  Inc(FBlocks[LBlock].RowCount, LAdded);
  { K114: 全局块行前缀增量维护——先重建前缀（异常时 TotalRows 仍旧值），再增量 TotalRows，保证异常路径一致 }
  FLayout.ShiftOffsets(LBlock, FBlocks);
  FLayout.IncTotal(LAdded);
end;

function TScrollbackModel.FindBlockForRow(AViewRow0: Int64;
  out ABlock, AWithinRow: Integer): Boolean;
begin
  Result := FLayout.FindBlockForRow(AViewRow0, FBlocks, ABlock, AWithinRow);
end;

function TScrollbackFoldOptions.IsExpanded(AIndex: Integer): Boolean;
var
  I: Integer;
begin
  for I := 0 to System.Length(Expanded) - 1 do
    if Expanded[I] = AIndex then
      Exit(True);
  Result := False;
end;

function TScrollbackModel.ViewportLines(AViewRow0: Int64; AHeight: Integer;
  out ALines: array of TScrollbackViewLine): Integer;
begin
  Result := ViewportLinesFold(AViewRow0, AHeight, Default(TScrollbackFoldOptions),
    ALines, Default(TTextSelection));
end;

function TScrollbackModel.ViewportLinesFold(AViewRow0: Int64; AHeight: Integer;
  const AFold: TScrollbackFoldOptions;
  out ALines: array of TScrollbackViewLine;
  const ASelection: TTextSelection): Integer;
begin
  { 门面委托：虚拟化/折叠/选区 全部由 TScrollbackViewportFacade 承载（零拷贝视口） }
  Result := TScrollbackViewportFacade.Build(AViewRow0, AHeight, FBlocks, FLayout, AFold, ALines, ASelection);
end;

{$IF 0} // 门面拆分后旧体保留为存档（编译期屏蔽，防回归对照）
function TScrollbackModel_ViewportLinesFold_Dead(AViewRow0: Int64; AHeight: Integer;
  const AFold: TScrollbackFoldOptions;
  out ALines: array of TScrollbackViewLine;
  const ASelection: TTextSelection): Integer;
var
  LBlock, LWithin: Integer;
  LRowsLeft: Integer;
  LRow: Integer;
  LPos, LLen, LSeg: Integer;
  LRowOff: Integer;
  LMaxRows: Integer;
  LGroupRun: Integer;
  LGroupSkip: Integer;
  LRemainBlock: Int64;
  LSpanIdx: Integer;
  LFoldThis: Boolean;
  LFoldLimit: Integer;
  LBlockLineAcc: Integer;
  LSegIdx: Integer;
begin
  Result := 0;
  if AHeight <= 0 then
    Exit;
  if not FindBlockForRow(AViewRow0, LBlock, LWithin) then
    Exit;
  LRowsLeft := AHeight;
  LGroupRun := 0;
  LGroupSkip := 0;
  LBlockLineAcc := 0;
  while (LBlock < System.Length(FBlocks)) and (LRowsLeft > 0) do
  begin
    { 树级折叠（TREE.md §3.1）：块落入折叠子树区间 → 区间首块首行产
    摘要 1 行，区间内其余行跳过（不动 TotalRows/定位，同组级折叠） }
    LSpanIdx := 0;
    while (LSpanIdx < System.Length(AFold.TreeSpans)) and
      (AFold.TreeSpans[LSpanIdx].BlockTo < LBlock) do
      Inc(LSpanIdx);
    if (LSpanIdx < System.Length(AFold.TreeSpans)) and
      (LBlock >= AFold.TreeSpans[LSpanIdx].BlockFrom) and
      (LBlock <= AFold.TreeSpans[LSpanIdx].BlockTo) and
      not AFold.IsExpanded(LBlock) then
    begin
      LRemainBlock := AFold.TreeSpans[LSpanIdx].BlockTo - LBlock + 1;
      if LWithin = 0 then
      begin
        if (LRowsLeft > 0) and (Result < System.Length(ALines)) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := AFold.TreeSpans[LSpanIdx].Summary;
          ALines[Result].Hint := blhDim;
          ALines[Result].LogicalLine := -1;
          ALines[Result].SegIdx := 0;
          Inc(Result);
          Dec(LRowsLeft);
        end;
        LBlockLineAcc := LBlockLineAcc +
          LBlockLineCount(FBlocks, LBlock, LRemainBlock);
        Inc(LBlock, LRemainBlock);
      end
      else
      begin
        { 视口顶落在跨度中部：跳过剩余行（滚动后可见摘要） }
        LBlockLineAcc := LBlockLineAcc +
          LBlockLineCount(FBlocks, LBlock, LRemainBlock);
        Inc(LBlock, LRemainBlock);
      end;
      LWithin := 0;
      Continue;
    end;

    { 组级折叠：连续未展开 sbToolResult ≥ GroupMax → 第 GroupMax 个起合并 }
    LGroupSkip := 0;
    if (AFold.GroupMax > 0) and (LWithin = 0) and
      (FBlocks[LBlock].Kind = sbToolResult) and
      not AFold.IsExpanded(LBlock) then
    begin
      if FBlocks[LBlock].RowCount > 0 then
      begin
        if LGroupRun < AFold.GroupMax then
          Inc(LGroupRun)
        else
        begin
          LRemainBlock := 1;
          while (LBlock + LRemainBlock < System.Length(FBlocks)) and
            (FBlocks[LBlock + LRemainBlock].Kind = sbToolResult) and
            not AFold.IsExpanded(LBlock + LRemainBlock) do
            Inc(LRemainBlock);
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := '▸ ' + IntToStr(LRemainBlock) + ' more（Enter 展开）';
          end;
          Inc(Result);
          Dec(LRowsLeft);
          Inc(LBlock, LRemainBlock);
          { 全局逻辑行基数同步跳过的块 }
          LBlockLineAcc := LBlockLineAcc + LBlockLineCount(FBlocks,
            LBlock - LRemainBlock, LRemainBlock);
          Continue;
        end;
      end;
    end
    else if (LGroupRun > 0) and (FBlocks[LBlock].Kind <> sbToolResult) then
      LGroupRun := 0;

    { 单块行数折叠：折叠上限按块特征（VIEWS.md §2.2 折叠列）：
      file_* → 头 1 行；thinking → 2 行；sbToolResult → 选项阈值 }
    LMaxRows := 0;
    LFoldLimit := 0;
    LFoldThis := False;
    if (not AFold.IsExpanded(LBlock)) and
      (FoldLimitFor(FBlocks[LBlock], AFold) > 0) and
      (FBlocks[LBlock].RowCount > FoldLimitFor(FBlocks[LBlock], AFold)) then
    begin
      LFoldLimit := FoldLimitFor(FBlocks[LBlock], AFold);
      LMaxRows := LFoldLimit;
      LFoldThis := True;
    end;
    { 前缀和二分：RowOffsets[LRow] <= LWithin < RowOffsets[LRow+1] → 逻辑行 LRow。
      视口按逻辑行粒度取景（wrap 不跨逻辑行，向上对齐）。 }
    LRowOff := 0;
    LRow := System.Length(FBlocks[LBlock].Lines) - 1;
    while LRowOff < LRow do
    begin
      LSeg := (LRowOff + LRow) div 2;
      if FBlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
        LRowOff := LSeg + 1
      else
        LRow := LSeg;
    end;
    LRow := LRowOff;
    LWithin := 0;
    while (LRow < System.Length(FBlocks[LBlock].Lines)) and (LRowsLeft > 0) do
    begin
      LPos := 0;
      LLen := System.Length(FBlocks[LBlock].Lines[LRow].Chars);
      if LLen = 0 then
      begin
        if Result < System.Length(ALines) then
        begin
          ALines[Result].BlockIndex := LBlock;
          ALines[Result].Text := '';
          ALines[Result].Hint := blhNormal;
          ALines[Result].LogicalLine := LRow;
          ALines[Result].SegIdx := 0;
          AddSelRunsToLine(FBlocks[LBlock].Lines[LRow].Chars, 0, 0, 0,
            LBlockLineAcc + LRow, ASelection, ALines[Result]);
        end;
        Inc(Result);
        Dec(LRowsLeft);
        if LMaxRows > 0 then
          Dec(LMaxRows);
      end
      else
      begin
        LSegIdx := 0;
        while (LRowsLeft > 0) and (LPos < LLen) do
        begin
          { NoWrap 行（mermaid art）：整行一段，不折行 }
          if NoWrapAt(FBlocks[LBlock], LRow) then
            LSeg := LLen - LPos
          else
            LSeg := SliceByWidth(PAnsiChar(FBlocks[LBlock].Lines[LRow].Chars),
              LLen, LPos, FLayout.WrapWidth);
          if LSeg <= 0 then
            LSeg := 1;
          if Result < System.Length(ALines) then
          begin
            ALines[Result].BlockIndex := LBlock;
            ALines[Result].Text := System.Copy(
              FBlocks[LBlock].Lines[LRow].Chars, LPos + 1, LSeg);
            ALines[Result].Hint := blhNormal;
            ALines[Result].LogicalLine := LRow;
            ALines[Result].SegIdx := LSegIdx;
            { 首段行特征加工（VIEWS.md §2.2；wrap 前语义——此处为 wrap 后首段）：
              thinking 首行 ··· 前缀；file_* 头行 ✎/▸ }
            if (LSegIdx = 0) and (LRow = 0) then
              DecorateFirstSegment(FBlocks[LBlock], ALines[Result]);
            { 段列基准 = 段号 × FLayout.WrapWidth（除最后段外均满宽） }
            AddSelRunsToLine(FBlocks[LBlock].Lines[LRow].Chars,
              LSegIdx * FLayout.WrapWidth, LPos, LSeg, LBlockLineAcc + LRow,
              ASelection, ALines[Result]);
            Inc(LSegIdx);
          end;
          Inc(Result);
          Inc(LPos, LSeg);
          Dec(LRowsLeft);
          if LMaxRows > 0 then
            Dec(LMaxRows);
        end;
      end;
      Inc(LRow);
      if LFoldThis and (LMaxRows = 0) then
      begin
        { 折叠截断：摘要行（剩余渲染行数）+ 跳过该块剩余行。
          K68：思考块摘要走 grok 式头行（时长/回退），非 N more 计数 }
        if (LRowsLeft > 0) and (Result < System.Length(ALines)) then
        begin
          ALines[Result].BlockIndex := LBlock;
          if FBlocks[LBlock].IsThink then
            ALines[Result].Text := ThinkFoldSummaryText(FBlocks[LBlock])
          else
            ALines[Result].Text := '… ' +
              IntToStr(FBlocks[LBlock].RowCount - LFoldLimit) +
              ' more（Enter 展开）';
          ALines[Result].Hint := blhDim;
          ALines[Result].LogicalLine := -1;
          ALines[Result].SegIdx := 0;
          Inc(Result);
          Dec(LRowsLeft);
        end;
        Break;
      end;
    end;
    { 全局逻辑行基数推进当前块 }
    LBlockLineAcc := LBlockLineAcc + System.Length(FBlocks[LBlock].Lines);
    Inc(LBlock);
  end;
end;
{$ENDIF}

function TScrollbackModel.StickyHeader(AViewRow0: Int64): TScrollbackViewLine;
var
  LBlock, LWithin: Integer;
begin
  Result.BlockIndex := -1;
  if not FindBlockForRow(AViewRow0, LBlock, LWithin) then
    Exit;
  { 正停在 User 块头：无需 sticky }
  if (FBlocks[LBlock].Kind = sbUser) and (LWithin = 0) then
    Exit;
  { 向上找最近 sbUser 块（块表有序，线性回溯即可） }
  Dec(LBlock);
  while LBlock >= 0 do
  begin
    if FBlocks[LBlock].Kind = sbUser then
    begin
      Result.BlockIndex := LBlock;
      if System.Length(FBlocks[LBlock].Lines) > 0 then
        Result.Text := FBlocks[LBlock].Lines[0].Chars;
      Exit;
    end;
    Dec(LBlock);
  end;
end;

function TScrollbackModel.BlockCount: Integer;
begin
  Result := System.Length(FBlocks);
end;

{ 全局逻辑行 → 块（逻辑行数前缀和单调 → 二分；越界 -1） }
function TScrollbackModel.BlockIndexForLogicalRow(
  AGlobalLogicalRow: Int64): Integer;var
  LLo, LHi, LMid: Integer;
  LAcc: Int64;
begin
  Result := -1;
  if (AGlobalLogicalRow < 0) or
    (AGlobalLogicalRow >= LBlockLineCount(FBlocks, 0, System.Length(FBlocks))) then
    Exit;
  LLo := 0;
  LHi := System.Length(FBlocks) - 1;
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    LAcc := LBlockLineCount(FBlocks, 0, LMid);
    if LAcc <= AGlobalLogicalRow then
    begin
      Result := LMid;
      LLo := LMid + 1;
    end
    else
      LHi := LMid - 1;
  end;
end;

function TScrollbackModel.RowBlockIndex(AViewRow0: Int64): Integer;
var
  LWithin: Integer;
begin
  if FindBlockForRow(AViewRow0, Result, LWithin) then
    Exit;
  Result := -1;
end;

{ 块 → 首行显示行号（S39 定位导航）：K114 前缀 O(1) 查表——门面委托 }
function TScrollbackModel.BlockStartRow(ABlockIndex: Integer): Int64;
begin
  Result := FLayout.BlockStartRow(ABlockIndex, FLayout.TotalRows, System.Length(FBlocks));
end;

function TScrollbackModel.ViewRowToLogicalPos(AViewRow0: Int64; ARow, AX: Integer;
  out ALogicalLine: Integer; out ACol: Integer): Boolean;
var
  LBlock, LWithin: Integer;
  LRowOff, LRow, LSeg: Integer;
  LAcc: Int64;
  I: Integer;
begin
  Result := False;
  ALogicalLine := -1;
  ACol := 0;
  if ARow < 0 then
    Exit;
  if not FindBlockForRow(AViewRow0 + ARow, LBlock, LWithin) then
    Exit;
  if LWithin >= FBlocks[LBlock].RowCount then
    Exit;
  { 块内逻辑行：RowOffsets 二分 }
  LRowOff := 0;
  LRow := System.Length(FBlocks[LBlock].Lines) - 1;
  while LRowOff < LRow do
  begin
    LSeg := (LRowOff + LRow) div 2;
    if FBlocks[LBlock].RowOffsets[LSeg + 1] <= LWithin then
      LRowOff := LSeg + 1
    else
      LRow := LSeg;
  end;
  { 全局逻辑行 = 块前缀 Lines 和 + 块内行 }
  LAcc := 0;
  for I := 0 to LBlock - 1 do
    Inc(LAcc, System.Length(FBlocks[I].Lines));
  ALogicalLine := LAcc + LRowOff;
  { 逻辑行内列 = wrap 段号 × FLayout.WrapWidth + 渲染列（宽字符感知的列坐标） }
  ACol := (LWithin - FBlocks[LBlock].RowOffsets[LRowOff]) * FLayout.WrapWidth + AX;
  if ACol < 0 then
    ACol := 0;
  Result := True;
end;

function TScrollbackModel.LogicalLineText(ALogicalLine: Integer): string;
var
  LAcc: Int64;
  I: Integer;
begin
  Result := '';
  if (ALogicalLine < 0) or (System.Length(FBlocks) = 0) then
    Exit;
  LAcc := 0;
  for I := 0 to System.Length(FBlocks) - 1 do
  begin
    if ALogicalLine < LAcc + System.Length(FBlocks[I].Lines) then
    begin
      Result := FBlocks[I].Lines[ALogicalLine - LAcc].Chars;
      Exit;
    end;
    Inc(LAcc, System.Length(FBlocks[I].Lines));
  end;
end;

function TScrollbackModel.LogicalLineCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.Length(FBlocks) - 1 do
    Inc(Result, System.Length(FBlocks[I].Lines));
end;

function TScrollbackModel.BlockAt(AIndex: Integer): TScrollbackBlock;
begin
  Result := FBlocks[AIndex];
end;

function TScrollbackModel.TotalRows: Int64;
begin
  Result := FLayout.TotalRows;
end;

function TScrollbackModel.WrapWidth: Integer;
begin
  Result := FLayout.WrapWidth;
end;

end.
