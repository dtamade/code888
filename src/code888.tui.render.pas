unit code888.tui.render;

{**
 * M13 S5 — 流式增量渲染器。
 *
 * 把 TScrollbackModel 视口增量写进 core.tui TBuffer：
 * 上一帧行缓存（文本 + 块样式）比较，稳定前缀命中 → 零重写，
 * 只有变化行走 SetString（自然标 dirty），下游 DiffInto 单行输出。
 * 对齐 codex streaming「stable prefix + 末块增量」。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.text.conv,
  code888.version,
  code888.tui.scrollback.types,
  code888.tui.scrollback.model,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.editor.highlight,
  code888.tui.blockrender,
  code888.tui.img,
  code888.tui.theme,
  code888.tui.dirty,
  code888.tui.rowrender;

type
  { 按块 Kind 的样式表 + 行特征样式（VIEWS.md §2.2 diff/header/note） }
  TRenderTheme = record
    { P2-169 fade 目标底色：块淡入时文字向主题 Bg 收敛（样式自带 Bg
      的面板面/选区底在行服务内优先）。 }
    Bg: TColor;
    User: TStyle;
    Agent: TStyle;
    ToolCall: TStyle;
    ToolResult: TStyle;
    Error: TStyle;
    System: TStyle;
    DiffAdd: TStyle;
    DiffDel: TStyle;
    DiffInfo: TStyle;
    SyntaxPalette: array[TTuiTokenKind] of TTuiSyntaxStyle;  { S17b/E3-T8 token 样式 }
    { E3-T8 行装饰配色（围栏行 tint；编辑页用同一构造器，主题单源）。 }
    Decor: TTuiRowDecorStyle;
  end;

  { T2 半块解码 LRU 槽（容量走 version 单源 CODE888_TUI_IMAGE_LRU_CAP；
    空槽 BlockIndex=-1；失败亦缓存，fail-closed 不反复试解）。 }
  TTuiHalfSlot = record
    BlockIndex: Integer;
    Valid: Boolean;
    Cols: Integer;
    Rows: Integer;
    Cells: TTuiHalfCells;
  end;
  PTTuiDirtySet = ^TTuiDirtySet;

const
  { G11 视口 span 索引块区间上限（entries；超限回落旧逐行路，语义不变）。 }
  kTuiSpanIndexCap = 4096;
  { E2-T1 单行升级 token 帽（超帽截断；core 侧 MaxTokens 语义同形；
    本地冻结面见 CONTRACT §E1.4）。 }
  kTuiEditorTokenCap = 256;

type
  { G11 视口块→span 索引（DoRender 内每帧重建，随视口失效，无跨帧滞留；
    SpanOf[i] = 块 (FirstBlock+i) 的归属 span 下标，-1 = 无归属；
    空索引（SpanOf=nil）= 未建，调用方回落旧逐行路）。 }
  TViewportSpanIndex = record
    FirstBlock: Integer;
    LastBlock: Integer;
    SpanOf: array of Integer;
  end;

  TImagePlaceRec = record
    Top: Integer;
    Cols: Integer;
    Rows: Integer;
    Meta: TTuiImageMeta;
    Bytes: TBytes;
    { 刀 55：Half=True 时 Cells 携带半块像素（Bytes/Encoded 不用） }
    Half: Boolean;
    Cells: TTuiHalfCells;
    { 刀 60 source-crop：部分可见块的源带。Band0 = 半块矩阵行偏移
      （cell 单位）；SrcY/SrcH = kitty 源像素带（SrcH=0 = 整图） }
    Band0: Integer;
    SrcY: Integer;
    SrcH: Integer;
  end;
  TImagePlaceArray = array of TImagePlaceRec;

{ LRU 原语（纯过程；空表/负块号 fail-closed；DoRender 与门测共用同一条实现）。 }
function TuiHalfCacheFind(const ASlots: array of TTuiHalfSlot;
  ABlock: Integer): Integer;
procedure TuiHalfCacheStore(var ASlots: array of TTuiHalfSlot;
  var ANext: Integer; ABlock: Integer; AValid: Boolean;
  ACols, ARows: Integer; const ACells: TTuiHalfCells);

{ G11 块→span 索引纯函数（Q2；DoRender 每帧建一次 + 行 O(1) 查询；
  与旧 ChromeDimmed 内联搜索逐分支一致，门测 span-index-equiv 锁定）。 }
{ 块归属 span 下标（首个命中；无命中 -1；旧逐行扫的单源抽离）。 }
function SpanIndexOfBlock(const ASpans: array of TTreeFoldSpan;
  ABlock: Integer): Integer;
{ 视口行数组建索引（只读 AView 前 ACount 行的 BlockIndex；
  超 kTuiSpanIndexCap 区间回落空索引，调用方走旧路）。 }
procedure BuildViewportSpanIndexFromView(
  const AView: array of TScrollbackViewLine; ACount: Integer;
  const ASpans: array of TTreeFoldSpan; out AIndex: TViewportSpanIndex);
{ 索引查询（O(1)；越界/空索引 → -1，与无命中同值）。 }
function ViewportSpanLookup(const AIndex: TViewportSpanIndex;
  ABlock: Integer): Integer;
{ 给定 span 下标的弱化判定（与旧 ChromeDimmed 同语义；下标非法 → False）。 }
function ChromeDimmedIndexed(const ASpans: array of TTreeFoldSpan;
  ASpanIdx: Integer): Boolean;

type
  { 增量视口渲染器：行缓存 / token 池 / 列映射 / 回读判据全部委托单源
    行渲染服务 `code888.tui.rowrender.TRowRenderService`（E3-T3 W2a）；
    本类只保留每帧编排、围栏状态机、图片面与滞留视图映射。 }
  TScrollbackRenderer = class
  private
    FService: TRowRenderService;      { 单源行服务（本页一实例；CONTRACT §49C） }
    FRow0: Int64;
    FPrevRowCount: Integer;           { 上帧 painted 行数（视口变矮清尾用） }
    FFlowBlock: Integer;               { 行流缓存对应块；-1 无效 }
    FFlow: TBlockRenderLineArray;
    { S46：末帧视图行滞留（命中链扣减边框行；滚动区相对行 → LView 下标，
      sticky 行已剔除；逐帧覆盖，无渲染则 FLastCount = 0）。 }
    FLastView: array of TScrollbackViewLine;
    FLastCount: Integer;
    FLastSticky: Boolean;            { 滞留帧含 sticky 首行（下标换算用） }
    FLastGen: Int64;                 { 滞留帧模型世代（失配即过期，不映射） }
    FLastRow0: Int64;                { 滞留帧视口首行（滚动后失配，不映射） }
    { 刀 55：半块像素解码缓存（T2 LRU：CAP 槽 round-robin，
      块切换命中零重解；ipHalfBlock 协议时每帧行循环命中同一图片块
      不重复解码；失败亦缓存，fail-closed 不反复试解） }
    FHalfBlock: Integer;               { 当前镜像块索引；-1 无效 }
    FHalfValid: Boolean;               { 当前镜像解码+缩放成功 }
    FHalfCols: Integer;                { 当前镜像 cell 网格宽 }
    FHalfRows: Integer;                { 当前镜像 cell 网格高 }
    FHalfCells: TTuiHalfCells;         { 当前镜像行序 fg/bg 颜色对 }
    FHalfCache: array of TTuiHalfSlot; { LRU 槽（len=CAP，空槽 BlockIndex=-1） }
    FHalfNext: Integer;                { round-robin 逐出游标 }
    { t04：末帧选区哈希复用统计（门测锁定每行每帧≤1次；计数器本身
      为 Int64 加法，零堆分配；稳态语义见 DoRender LSelHash 单点复用） }
    FLastHashRows: Integer;            { 末帧视口行数 }
    FLastHashEvals: Integer;           { 末帧 SelRunsHash 求值次数（恒=行数） }
    { t13h：围栏基缓存。视口首行所在块的块首→该行要重扫一遍状态机，
      (世代, Row0) 不变时直接复用——动画期每帧在**同一视口**重渲，没有缓存
      就是每帧白扫一遍。世代或首行一变即失效。 }
    FFenceGen: Int64;
    FFenceRow0: Int64;
    FFenceIn: Boolean;
    FFenceLang: TLangId;
    { G11 围栏缓存扩展键（块首 + 配置指纹 + 滚动增量；见 SeedFence）。
      FFenceBlock/FFenceRow = 缓存状态此前的位置（该行之前的状态）；
      FFenceWrap = 配置指纹（wrap 宽，世代已覆模型变更，此处双保险）。 }
    FFenceBlock: Integer;
    FFenceRow: Integer;
    FFenceWrap: Integer;
    { G11 计数探针（只读属性对外；门测断言用；整数加法零堆分配）。 }
    FHalfDecodes: Integer;   { DecodeHalfCached 实际解码次数（未命中） }
    FFenceHits: Integer;     { 围栏缓存同键命中次数 }
    FFenceResumes: Integer;  { 围栏同块滚动增量复用次数 }
    FFenceFulls: Integer;    { 围栏全扫次数 }
    FDirty: TTuiDirtySet;
    { E3-T3 W2a 视图缓存：键命中（内容修订/视口窗/折叠快照/选区全同）时
      直接复用上帧视口行与 span 索引，不重建、不分配。折叠选项快照为
      深拷贝——调用方可能原地改 Expanded/TreeSpans，别名会让比较失效。 }
    FView: array of TScrollbackViewLine;  { 视口行工作数组（容量只增） }
    FViewCount: Integer;
    FViewValid: Boolean;
    FViewRev: Int64;
    FViewRow0: Int64;
    FViewHeight: Integer;
    FViewFold: TScrollbackFoldOptions;
    FViewSel: TTextSelection;
    FSpanIndex: TViewportSpanIndex;       { 与 FView 同帧构建/复用 }
    function ViewCacheHit(AModel: TScrollbackModel; ARow0: Int64;
      AHeight: Integer; const AFold: TScrollbackFoldOptions;
      const ASelection: TTextSelection): Boolean;
    function EnsureView(AModel: TScrollbackModel; ARow0: Int64;
      AHeight: Integer; const AFold: TScrollbackFoldOptions;
      const ASelection: TTextSelection): Integer;
    procedure ViewCacheStore(AModel: TScrollbackModel; ARow0: Int64;
      AHeight, ACount: Integer;
      const AFold: TScrollbackFoldOptions;
      const ASelection: TTextSelection);
    procedure ViewCacheDrop;
    function FlowFor(AModel: TScrollbackModel; ABlock: Integer):
      TBlockRenderLineArray;
    { 单源 token 供词：scrollback 行级分词（per-line 纯函数；内容键池在
      行服务内 O(1) 命中）。AGen 不参与——分词只依赖行体 + 语言。 }
    procedure RowTokensInto(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
      AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer;
      out ANeeded: Integer);
    function GetTokenizeCalls: Integer;
    function GetTokenizeHits: Integer;
    { t04 单一实现入口（公开 Render 双重载均转发至此；零重复逻辑） }
    procedure DoRender(AModel: TScrollbackModel; ARow0: Int64;
      ABuf: TBuffer; const ATheme: TRenderTheme;
      const AFold: TScrollbackFoldOptions;
      const ASelection: TTextSelection; AHeight: Integer;
      ATopRow: Integer; AImagePixels: Boolean; ALeftX, AColWidth: Integer);
    { t13h 围栏基：视口首行 (ABlock, ARow) 之前的状态机结果，写入缓存。 }
    procedure SeedFence(AModel: TScrollbackModel; ARow0: Int64;
      ABlock, ARow: Integer);
  public
    constructor Create;
    destructor Destroy; override;

    { 渲染视口 [ARow0, ARow0+AHeight) 到 ABuf 从 ATopRow 起的 AHeight 行。
      AHeight 缺省 = 整个 buffer 高（三区布局下滚动区 < 全屏，由 session 指定）。
      AFold 折叠选项；sticky 头存在时首行 = sticky 行、内容下移一行。
      单一入口（规范形重载为唯一真路；行循环单点实现于 DoRender）。 }
    procedure Render(AModel: TScrollbackModel; ARow0: Int64;
      ABuf: TBuffer; const ATheme: TRenderTheme;
      const AFold: TScrollbackFoldOptions; AHeight: Integer = -1;
      ATopRow: Integer = 0; ALeftX: Integer = 0;
      AColWidth: Integer = 0); overload;

    { 单一入口（规范形）：带选区 + 像素协议全参；上一重载转发至此，
      行循环单点实现。
      SESSION-TREE：ALeftX = 主列左缘（左树在场 = 32，否则 0），
      AColWidth = 主列宽（0 = 整 buffer 宽；换行宽度与图片居中同源）。 }
    procedure Render(AModel: TScrollbackModel; ARow0: Int64;
      ABuf: TBuffer; const ATheme: TRenderTheme;
      const AFold: TScrollbackFoldOptions;
      const ASelection: TTextSelection; AHeight: Integer = -1;
      ATopRow: Integer = 0; AImagePixels: Boolean = False;
      ALeftX: Integer = 0; AColWidth: Integer = 0); overload;

    { S46：滚动区相对行 → 末帧映射。True = 滞留可用；AChromeBlock >= 0 命中
      边框行（归属块，AAdjusted 无效），否则 AAdjusted = 该行减其上方边框行数。
      世代/首行失配（滞留帧过期）→ False，走旧路径。
      t04 内聚：滞留有效性由 Render 写入的模型世代 + 首行守卫判定；
      快照重排增世代自动过期，fold 切换由下帧 Render 刷新（调用方无需
      手动作废，见 session t04 迁移）。 }
    function MapViewRow(ARow: Integer; AGen: Int64; ARow0: Int64;
      out AAdjusted: Integer; out AChromeBlock: Integer): Boolean;
    { S46：作废滞留（fold 切换等非模型变更；重渲后自然刷新）。
      T4 去向：转正保留一版（fold 切换手动作废，fold.pas:112 仍调；
      见 docs/tui/view-ruling.md COMPAT 删版号节）；时序仍由 Render 世代通知内聚。 }
    procedure InvalidateLastView;
    { S46：跟随收敛测量——只走行映射（不画、不碰滞留）：返回满帧短缺行数
      （sticky 占 1 行已扣；>0 即走到模型尾，锚点过头）。调用方回扣锚点
      至多 3 轮后只画一次（同 buffer 多次重绘会留短盖长的残边，
      行服务只画文本列不扫尾）。
      t04 内聚：无状态纯函数（不读/不写滞留与文本缓存），时序由调用方
      单次 Render 收口。 }
    function MeasureViewShortfall(AModel: TScrollbackModel; ARow0: Int64;
      const AFold: TScrollbackFoldOptions; AHeight: Integer): Integer;

    procedure ClearCache;
    function DirtyIsMarked(AY: Integer): Boolean;
    procedure ClearDirtyMarks;
    { T2：composer cursor 行显式记账的集合出口（frame 经此传 ASet；
      脏语义与图片直写同一 FDirty，单源）。 }
    function DirtySet: PTTuiDirtySet;
    { T3：图片面方法（DoRender 瘦身；零新语义，逐分支与旧内联一致）。
      DecodeHalfCached = LRU 未命中解码后入槽 / 命中镜像恢复；
      SettleTrackedBlock = 结算当前跟踪图片块（原 SettlePlace 嵌套过程上移）；
      CollectImageRow = 块边界登记（首行/块切换登记 + 末行更新）；
      PaintImageRow = 图片行占位文本化 + 解码 + 边界登记装配；
      PaintContentRow = 行视图/行样式装配 → 单源行服务 RenderLine
      （E3-T3 W2a：行缓存 + 回读 + 列映射 + token 池 + 计数器全在
      rowrender；DoRender 单调用点）；
      PlaceImages = 循环末统一放置（居中 + ▀ 直写 + 标脏）。 }
    procedure DecodeHalfCached(ABlockIdx: Integer; const AImg: TScrollbackImage);
    procedure SettleTrackedBlock(var AImgBlock, AImgTop, AImgLastRow,
      ACurrBand0: Integer; AImagePixels: Boolean; AModel: TScrollbackModel;
      var APlaces: TImagePlaceArray; var APlaceCount: Integer);
    procedure CollectImageRow(AIdx, ADstRow: Integer;
      const AView: array of TScrollbackViewLine;
      var AImgBlock, AImgTop, AImgLastRow, ACurrBand0: Integer;
      AImagePixels: Boolean; AModel: TScrollbackModel;
      var APlaces: TImagePlaceArray; var APlaceCount: Integer);
    procedure PaintImageRow(AIdx, ADstRow: Integer;
      var AView: array of TScrollbackViewLine;
      AModel: TScrollbackModel; AImagePixels: Boolean;
      var AImgBlock, AImgTop, AImgLastRow, ACurrBand0: Integer;
      out ACurrHalf: Boolean;
      var APlaces: TImagePlaceArray; var APlaceCount: Integer);
    procedure PaintContentRow(AIdx, ADstRow: Integer; ARow0: Int64;
      var AView: array of TScrollbackViewLine; AKind: TScrollbackKind;
      AChromeDim, ACurrHalf: Boolean;
      ABuf: TBuffer; const ATheme: TRenderTheme;
      AModel: TScrollbackModel;
      const AFold: TScrollbackFoldOptions; ALeftX: Integer);
    procedure PlaceImages(ABuf: TBuffer;
      var APlaces: TImagePlaceArray; APlaceCount: Integer;
      ALeftX, AColW: Integer);
    { t04 门测探针（只读零分配）：末帧行数 / 末帧选区哈希求值次数。
      不变量 LastFrameHashEvals <= LastFrameRows（单点复用证据）。 }
    property LastFrameRows: Integer read FLastHashRows;
    property LastFrameHashEvals: Integer read FLastHashEvals;
    { G11 计数探针（只读零分配；门测断言缓存命中行为用）。
      Tokenize 计数代理单源行服务（TokCalls/TokHits），语义与旧缓存同：
      lgNone/空行不触词不计。 }
    property HalfDecodeCount: Integer read FHalfDecodes;
    property TokenizeCalls: Integer read GetTokenizeCalls;
    property TokenizeHits: Integer read GetTokenizeHits;
    property FenceCacheHits: Integer read FFenceHits;
    property FenceResumes: Integer read FFenceResumes;
    property FenceFullScans: Integer read FFenceFulls;
  end;

{ 六种块样式（经 core.tui 构建；Error 用主题 Err 色） }
function DefaultRenderTheme(const T: TTuiTheme): TRenderTheme;

{ 按块 Kind 取样式 }
function StyleForKind(const ATheme: TRenderTheme; AKind: TScrollbackKind): TStyle;

{ E2-T1 升级面 token 消费（render 唯一升级消费点；冻结面见 CONTRACT §E1.4）：
  ALine 在前沿内（0 <= ALine <= AFrontier）经 core 文档域 `UpgradeTokens`
  取真分词（栈缓冲 + 九值映射 + 1-based→0-based 字节换算，见 §E1.1-4），
  否则回落首屏 `TokenizeLine(AText, ALang)`——**渲染永不触发同步分词**
  （前沿外走行级，帧预算零惊喜）。升级面未建（AH=nil）或空结果同样回落。 }
function TuiEditorLineTokens(AH: TEditorHighlight; ALine, AFrontier: Integer;
  const AText: string; ALang: TLangId): TTuiTokenArray;

{ E3-T3 零分配 Into 面（升级面与行级回落共用同一九值映射/坐标换算单源；
  TuiEditorLineTokens 转发至此，数组面只服务门测与旧调用点）。
  AOut 容量 ACap；ANeeded = 真实 token 数（可 > ACap → 调用方扩容重取一次）。
  AP/ALen 为行体视图：前沿内不用（升级面按行号取），回落面零拷贝分词。 }
procedure EditorTokensInto(AH: TEditorHighlight; ALine, AFrontier: Integer;
  AP: PAnsiChar; ALen: Integer; ALang: TLangId;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);

{ T2 反色单源：反色唯一实现是 rowrender.TuiRowInvertStyle（render.row
  只保留旧名转发）。 }

{ 选区区间哈希（纯函数；行选区缓存键。薄转发 rowrender.TuiSelRunsHash，
  实现委托 core checksum.fnv64 增量步进，零堆分配；仅缓存比较用，
  值不落盘不跨进程比较） }
function SelRunsHash(const ARuns: array of TScrollbackSelRun): QWord;

implementation

uses
  { E2-T1：升级 token 九值映射的源枚举（TToken/TTokenKind/PToken）在此取用；
    与 code888.tui.syntax 的同名值（tkKeyword/tkString/tkComment/tkNumber/
    tkAdded/tkRemoved）双域共存，故函数体内两侧枚举**全限定**，不靠 uses
    序消歧。 }
  nextpas.core.tui.widget.syntax,
  { U7a：滞留帧有效性经 checkpoint 冻结判据单源（view 内聚，禁回指 session 聚合） }
  code888.tui.scrollback.projection,
  { G-34：帧内分阶段计时（tui.frame.viewport-lines / tui.frame.paint）。 }
  code888.diag.profile;

function DefaultRenderTheme(const T: TTuiTheme): TRenderTheme;
begin
  Result.Bg := T.Bg;
  Result.User := StyleFgBg(T.Text, T.Surface);
  Result.Agent := StyleFg(T.Text);
  Result.ToolCall := StyleFg(T.Dim);
  Result.ToolResult := StyleFg(T.Soft);
  Result.Error := StyleFg(T.Err);
  Result.System := StyleFg(T.Info);
  Result.DiffAdd := StyleFg(T.Ok);
  Result.DiffDel := StyleFg(T.Err);
  Result.DiffInfo := StyleFg(T.Info);
  Result.SyntaxPalette := T.SyntaxPalette;
  Result.Decor := TuiRowDecorStyleFor(T);
end;

function StyleForKind(const ATheme: TRenderTheme; AKind: TScrollbackKind): TStyle;
begin
  case AKind of
    sbUser: Result := ATheme.User;
    sbAgent: Result := ATheme.Agent;
    sbToolCall: Result := ATheme.ToolCall;
    sbToolResult: Result := ATheme.ToolResult;
    sbError: Result := ATheme.Error;
    sbSystem: Result := ATheme.System;
    sbImage: Result := ATheme.Agent;
  end;
end;

{ E2-T1 升级面 token 消费（见接口注；九值映射 CONTRACT §E1.1-4：
  tkNormal→tkText、tkSymbol→tkOperator、tkDirective→tkType、tkAdded/
  tkRemoved 1:1（R38 追加））。
  E3-T3：映射与 1-based→0-based 换算只在 `EditorTokensInto` 一处；本数组面
  为薄包装（门测/旧调用点），渲染热路径直调 Into 面走 token 池零分配。 }
procedure EditorTokensInto(AH: TEditorHighlight; ALine, AFrontier: Integer;
  AP: PAnsiChar; ALen: Integer; ALang: TLangId;
  AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer);
var
  LBuf: array[0..kTuiEditorTokenCap - 1] of TToken;
  LN, I, LLimit: Integer;
begin
  ANeeded := 0;
  if ACap < 0 then
    ACap := 0;
  { T2.7：单行帽先行——超过 CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINE_BYTES 的
    行直接回落纯文本（无 token），与 HighlightLineCapsOk 同一边界；
    避免渲染帧内对 1MiB 单行做两遍词法扫描。 }
  if not HighlightLineCapsOk(ALen) then
    Exit;
  { 前沿外（含未建升级面/负行号）：回落首屏行级，渲染不触发同步分词。
    lgFenceLine 是显示专用语言（围栏行可见化，行文本前缀解析），升级面
    不产该语言 token——必须绕过平面走行级，否则两相着色漂移。 }
  if (AH <> nil) and (ALine >= 0) and (ALine <= AFrontier) and
    (ALang <> lgFenceLine) then
  begin
    LN := AH.UpgradeTokens(ALine, @LBuf[0], kTuiEditorTokenCap);
    if LN > 0 then
    begin
      LLimit := LN;
      if LLimit > ACap then
        LLimit := ACap;
      for I := 0 to LLimit - 1 do
      begin
        { R38 修正：core `TToken.Start` 全族口径为 **1-based 列**（pascal/diff/
          markdown/shell 逐家核实：pascal `Emit(Start,…)` 取 1-based 扫描位、
          diff `LexEmit(…,1,…)`/markdown `LIndent+1` 同观；core 门测亦按 1
          起断言），本域 `TTuiToken.ByteFrom` 为 0-based——换算与九值词映射
          同在 `EditorTokensInto` 一处落地（§E1.6 单源），消费方零换算。 }
        AOut[I].ByteFrom := LBuf[I].Start - 1;
        AOut[I].ByteLen := LBuf[I].Len;
        case LBuf[I].Kind of
          nextpas.core.tui.widget.syntax.tkNormal:
            AOut[I].Kind := code888.tui.syntax.tkText;
          nextpas.core.tui.widget.syntax.tkKeyword:
            AOut[I].Kind := code888.tui.syntax.tkKeyword;
          nextpas.core.tui.widget.syntax.tkString:
            AOut[I].Kind := code888.tui.syntax.tkString;
          nextpas.core.tui.widget.syntax.tkComment:
            AOut[I].Kind := code888.tui.syntax.tkComment;
          nextpas.core.tui.widget.syntax.tkNumber:
            AOut[I].Kind := code888.tui.syntax.tkNumber;
          nextpas.core.tui.widget.syntax.tkDirective:
            AOut[I].Kind := code888.tui.syntax.tkType;
          nextpas.core.tui.widget.syntax.tkAdded:
            AOut[I].Kind := code888.tui.syntax.tkAdded;
          nextpas.core.tui.widget.syntax.tkRemoved:
            AOut[I].Kind := code888.tui.syntax.tkRemoved;
        else
          { tkSymbol → tkOperator（与首屏标点串同色） }
          AOut[I].Kind := code888.tui.syntax.tkOperator;
        end;
      end;
      ANeeded := LN;
      Exit;
    end;
  end;
  { 行级回落：零分配 Into（写满 ACap 前缀，报真实总数） }
  TokenizeLineInto(AP, ALen, ALang, AOut, ACap, ANeeded);
end;

{ 数组面薄包装：先按升级面帽取（超帽由 UpgradeTokens 截断，语义同旧），
  行级回落超帽时长行按需扩容重取一次（不截断）。 }
function TuiEditorLineTokens(AH: TEditorHighlight; ALine, AFrontier: Integer;
  const AText: string; ALang: TLangId): TTuiTokenArray;
var
  LNeed, LGot: Integer;
begin
  Result := nil;
  System.SetLength(Result, kTuiEditorTokenCap);
  EditorTokensInto(AH, ALine, AFrontier, PAnsiChar(AText),
    System.Length(AText), ALang, @Result[0], kTuiEditorTokenCap, LNeed);
  if LNeed > kTuiEditorTokenCap then
  begin
    System.SetLength(Result, LNeed);
    EditorTokensInto(AH, ALine, AFrontier, PAnsiChar(AText),
      System.Length(AText), ALang, @Result[0], LNeed, LGot);
  end
  else
    System.SetLength(Result, LNeed);
end;

{ 图片放置候选（sbImage 块可见行带收集；循环末统一放置：
  kitty 原生直传待 core P5 回接（TImageManager.Resolve 上层队列），当前
  一律半块 ▀ 色块 cell 直写可见带） }
const
  { ▀ U+2580 UPPER HALF BLOCK（UTF-8 三字节）；fg=上像素 bg=下像素。
    须保持 Byte 数组类型布局（untyped 形参按字节读）。
    布局断言见半块放置点（元素类型/数量一变即错位）。 }
  HalfBlockGlyph: array[0..2] of Byte = ($E2, $96, $80);



{ 块行流缓存（渲染器按块索引惰性重算；自定义渲染器经注册表生效） }
function TScrollbackRenderer.FlowFor(AModel: TScrollbackModel;
  ABlock: Integer): TBlockRenderLineArray;
var
  D: TBlockDispatch;
begin
  if (ABlock < 0) or (ABlock >= AModel.BlockCount) then
  begin
    Result := nil;
    Exit;
  end;
  if FFlowBlock <> ABlock then
  begin
    D := DispatchBlock(AModel.BlockAt(ABlock));
    FFlow := D.Renderer(AModel.BlockAt(ABlock));
    FFlowBlock := ABlock;
  end;
  Result := FFlow;
end;

{ 行特征：行流逻辑行 → Hint（合成行/越界 → blhNormal） }
function HintOf(const AView: TScrollbackViewLine;
  const AFlow: TBlockRenderLineArray): TBlockLineHint;
begin
  if (AView.LogicalLine < 0) or (AView.LogicalLine >= System.Length(AFlow)) then
    Exit(blhNormal);
  if AView.SegIdx > 0 then
    Exit(blhNormal);   { wrap 续段跟随块默认样式 }
  Result := AFlow[AView.LogicalLine].Hint;
end;

{ 行特征样式覆盖（VIEWS.md §2.2 视觉规范） }
function StyleForHint(const ATheme: TRenderTheme; const ABase: TStyle;
  AHint: TBlockLineHint): TStyle;
begin
  case AHint of
    blhDim: Result := ATheme.ToolResult;
    blhHeader: Result := ATheme.User;
    blhDiffAdd: Result := ATheme.DiffAdd;
    blhDiffDel: Result := ATheme.DiffDel;
    blhDiffInfo: Result := ATheme.DiffInfo;
    blhNote: Result := ATheme.DiffInfo;
    else Result := ABase;
  end;
end;

{ 选区区间哈希（薄转发单源 `rowrender.TuiSelRunsHash`；空数组返回偏移值，
  语义同 core；区间/数量变化必重写——门测 TestSelRunsHash 锁定） }
function SelRunsHash(const ARuns: array of TScrollbackSelRun): QWord;
begin
  if System.Length(ARuns) = 0 then
    Exit(TuiSelRunsHash(nil, 0));
  Result := TuiSelRunsHash(PTuiSelRun(@ARuns[0]), System.Length(ARuns));
end;

{ R27：原 ColumnCountOf（宽字符列数）已删——零调用点，且 tab 盲区会形成
  第二宽度口径；显示宽度单源走 selection.RowDisplayCol / RowDisplayStep。 }

{ T2 反色单源：唯一实现 rowrender.TuiRowInvertStyle（render.row 只转发）。 }

{ T2 LRU 原语实现（线性扫 CAP 槽；Store 只在 Find 未命中后调用，
  故无重复块；round-robin 逐出）。 }
function TuiHalfCacheFind(const ASlots: array of TTuiHalfSlot;
  ABlock: Integer): Integer;
var
  I: Integer;
begin
  if ABlock < 0 then
    Exit(-1);
  for I := 0 to System.Length(ASlots) - 1 do
    if ASlots[I].BlockIndex = ABlock then
      Exit(I);
  Result := -1;
end;

procedure TuiHalfCacheStore(var ASlots: array of TTuiHalfSlot;
  var ANext: Integer; ABlock: Integer; AValid: Boolean;
  ACols, ARows: Integer; const ACells: TTuiHalfCells);
var
  LCap: Integer;
begin
  LCap := System.Length(ASlots);
  if (LCap <= 0) or (ABlock < 0) then
    Exit;
  if (ANext < 0) or (ANext >= LCap) then
    ANext := 0;
  ASlots[ANext].BlockIndex := ABlock;
  ASlots[ANext].Valid := AValid;
  ASlots[ANext].Cols := ACols;
  ASlots[ANext].Rows := ARows;
  ASlots[ANext].Cells := ACells;
  ANext := ANext + 1;
  if ANext >= LCap then
    ANext := 0;
end;

{ G11 块→span 索引纯函数实现（Q2；与旧 ChromeDimmed 内联搜索逐分支一致；
  DoRender 每帧建一次 + 行 O(1) 查询；门测 span-index-equiv 锁定）。 }

function SpanIndexOfBlock(const ASpans: array of TTreeFoldSpan;
  ABlock: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to System.Length(ASpans) - 1 do
    if (ABlock >= ASpans[I].BlockFrom) and (ABlock <= ASpans[I].BlockTo) then
      Exit(I);
end;

function ChromeDimmedIndexed(const ASpans: array of TTreeFoldSpan;
  ASpanIdx: Integer): Boolean;
begin
  Result := False;
  if (ASpanIdx < 0) or (ASpanIdx > System.High(ASpans)) then
    Exit;
  Result := (ASpanIdx <> System.High(ASpans)) and
    (ASpans[ASpanIdx].State = rsDone);
end;

procedure BuildViewportSpanIndexFromView(
  const AView: array of TScrollbackViewLine; ACount: Integer;
  const ASpans: array of TTreeFoldSpan; out AIndex: TViewportSpanIndex);
var
  I, LFirst, LLast, LB, LLo, LHi, LSI: Integer;
begin
  AIndex.FirstBlock := 0;
  AIndex.LastBlock := -1;
  AIndex.SpanOf := nil;
  if ACount <= 0 then
    Exit;
  if ACount > System.Length(AView) then
    ACount := System.Length(AView);
  LFirst := -1;
  LLast := -1;
  for I := 0 to ACount - 1 do
  begin
    LB := AView[I].BlockIndex;
    if LB < 0 then
      Continue;
    if (LFirst < 0) or (LB < LFirst) then
      LFirst := LB;
    if (LLast < 0) or (LB > LLast) then
      LLast := LB;
  end;
  if (LFirst < 0) or (LLast < LFirst) then
    Exit;
  if Int64(LLast) - Int64(LFirst) + 1 > kTuiSpanIndexCap then
    Exit; { 超限回落空索引（调用方走旧逐行路），语义不变 }
  AIndex.FirstBlock := LFirst;
  AIndex.LastBlock := LLast;
  System.SetLength(AIndex.SpanOf, LLast - LFirst + 1);
  for I := 0 to System.Length(AIndex.SpanOf) - 1 do
    AIndex.SpanOf[I] := -1;
  { 区间填充首命中优先（span 序低者胜，与 SpanIndexOfBlock 一致；
    窗典型不交叠时建 O(S+R)，S=span 数，R=区间长）。 }
  for LSI := 0 to System.Length(ASpans) - 1 do
  begin
    LLo := ASpans[LSI].BlockFrom;
    if LLo < LFirst then
      LLo := LFirst;
    LHi := ASpans[LSI].BlockTo;
    if LHi > LLast then
      LHi := LLast;
    for LB := LLo to LHi do
      if AIndex.SpanOf[LB - LFirst] < 0 then
        AIndex.SpanOf[LB - LFirst] := LSI;
  end;
end;

function ViewportSpanLookup(const AIndex: TViewportSpanIndex;
  ABlock: Integer): Integer;
begin
  Result := -1;
  if (ABlock < AIndex.FirstBlock) or (ABlock > AIndex.LastBlock) then
    Exit;
  if (ABlock - AIndex.FirstBlock >= System.Length(AIndex.SpanOf)) then
    Exit;
  Result := AIndex.SpanOf[ABlock - AIndex.FirstBlock];
end;

{ T3 图片/行面方法实现（DoRender 瘦身；零新语义）。 }

procedure TScrollbackRenderer.DecodeHalfCached(ABlockIdx: Integer;
  const AImg: TScrollbackImage);
var
  LSlot: Integer;
begin
  LSlot := TuiHalfCacheFind(FHalfCache, ABlockIdx);
  if LSlot < 0 then
  begin
    FHalfBlock := ABlockIdx;
    Inc(FHalfDecodes); { G11 计数探针：实际解码次数（命中零解） }
    FHalfValid := TuiImageHalfBlockFromPng(AImg.Bytes,
      kTuiImageMaxCols, kTuiImageMaxRows,
      FHalfCols, FHalfRows, FHalfCells);
    TuiHalfCacheStore(FHalfCache, FHalfNext, FHalfBlock,
      FHalfValid, FHalfCols, FHalfRows, FHalfCells);
  end
  else
  begin
    FHalfBlock := ABlockIdx;
    FHalfValid := FHalfCache[LSlot].Valid;
    FHalfCols := FHalfCache[LSlot].Cols;
    FHalfRows := FHalfCache[LSlot].Rows;
    FHalfCells := FHalfCache[LSlot].Cells;
  end;
end;

procedure TScrollbackRenderer.SettleTrackedBlock(var AImgBlock, AImgTop,
  AImgLastRow, ACurrBand0: Integer; AImagePixels: Boolean;
  AModel: TScrollbackModel;
  var APlaces: TImagePlaceArray; var APlaceCount: Integer);
var
  LImgData: TScrollbackImage;
  LVis, LBand0, LPixY0, LPixY1: Integer;
  LCap: Integer;
begin
  if AImgBlock < 0 then
    Exit;
  LImgData := AModel.BlockAt(AImgBlock).Image;
  if (not LImgData.Meta.Valid) or (LImgData.FitCols <= 0) then
    Exit;
  LVis := AImgLastRow - AImgTop + 1;
  if (LVis <= 0) or (LVis > LImgData.FitRows) then
    Exit;
  { G11：像素/半块统一走缓存镜像（AImagePixels 保留作签名兼容，不再分支；
    失败 fail-closed：无 place，占位文本保留）。 }
  if not FHalfValid then
    Exit;
  if ACurrBand0 < 0 then
    ACurrBand0 := 0;
  LBand0 := ACurrBand0;
  LCap := System.Length(APlaces);
  if APlaceCount >= LCap then
  begin
    if LCap = 0 then LCap := 4 else LCap := LCap * 2;
    System.SetLength(APlaces, LCap);
  end;
  APlaces[APlaceCount].Top := AImgTop;
  APlaces[APlaceCount].Rows := LVis;
  APlaces[APlaceCount].Meta := LImgData.Meta;
  APlaces[APlaceCount].Band0 := LBand0;
  if (LBand0 > 0) or (LBand0 + LVis < LImgData.FitRows) then
  begin
    LPixY0 := LBand0 * LImgData.Meta.Height div LImgData.FitRows;
    LPixY1 := (LBand0 + LVis) * LImgData.Meta.Height div
      LImgData.FitRows;
    APlaces[APlaceCount].SrcY := LPixY0;
    APlaces[APlaceCount].SrcH := LPixY1 - LPixY0;
    if APlaces[APlaceCount].SrcH < 1 then
      APlaces[APlaceCount].SrcH := 1;
  end
  else
  begin
    APlaces[APlaceCount].SrcY := 0;
    APlaces[APlaceCount].SrcH := 0;
  end;
  { G11：像素/半块统一落缓存 cells（AImagePixels 保留作签名兼容，不再分支；
    FitCols 与解码格同源，居中公式同源，逐像素一致）。 }
  APlaces[APlaceCount].Half := True;
  APlaces[APlaceCount].Cols := FHalfCols;
  APlaces[APlaceCount].Cells := FHalfCells;
  Inc(APlaceCount);
end;

procedure TScrollbackRenderer.CollectImageRow(AIdx, ADstRow: Integer;
  const AView: array of TScrollbackViewLine;
  var AImgBlock, AImgTop, AImgLastRow, ACurrBand0: Integer;
  AImagePixels: Boolean; AModel: TScrollbackModel;
  var APlaces: TImagePlaceArray; var APlaceCount: Integer);
begin
  if (AView[AIdx].LogicalLine = 0) or
     (AImgBlock <> AView[AIdx].BlockIndex) then
  begin
    if AImgBlock >= 0 then
      SettleTrackedBlock(AImgBlock, AImgTop, AImgLastRow, ACurrBand0,
        AImagePixels, AModel, APlaces, APlaceCount);
    AImgBlock := AView[AIdx].BlockIndex;
    AImgTop := ADstRow;
    ACurrBand0 := AView[AIdx].LogicalLine;
  end;
  AImgLastRow := ADstRow;
end;

procedure TScrollbackRenderer.PaintImageRow(AIdx, ADstRow: Integer;
  var AView: array of TScrollbackViewLine;
  AModel: TScrollbackModel; AImagePixels: Boolean;
  var AImgBlock, AImgTop, AImgLastRow, ACurrBand0: Integer;
  out ACurrHalf: Boolean;
  var APlaces: TImagePlaceArray; var APlaceCount: Integer);
var
  LImg: TScrollbackImage;
begin
  ACurrHalf := False;
  LImg := AModel.BlockAt(AView[AIdx].BlockIndex).Image;
  if LImg.FitCols > 0 then
  begin
    { G11：像素/半块统一走 DecodeHalfCached 同源 LRU（cells 级复用，
      失败亦缓存 fail-closed；解码成功两路同 cells 落格）。
      失败占位保持旧语义：像素路全空白（无元数据行，K23 门测锁定），
      半块路首行元数据行（降级可读）。 }
    DecodeHalfCached(AView[AIdx].BlockIndex, LImg);
    if FHalfValid then
    begin
      AView[AIdx].Text := ' ';
      ACurrHalf := True;
    end
    else if AImagePixels then
      AView[AIdx].Text := ' '
    else if (AView[AIdx].LogicalLine = 0) and (AView[AIdx].SegIdx = 0) then
      AView[AIdx].Text := TuiImageMetaLine(LImg.Meta.Mime,
        LImg.Meta.Width, LImg.Meta.Height, LImg.Meta.ByteLen)
    else
      AView[AIdx].Text := ' ';
  end
  else if (AView[AIdx].LogicalLine = 0) and (AView[AIdx].SegIdx = 0) then
    AView[AIdx].Text := TuiImageMetaLine(LImg.Meta.Mime,
      LImg.Meta.Width, LImg.Meta.Height, LImg.Meta.ByteLen);
  CollectImageRow(AIdx, ADstRow, AView, AImgBlock, AImgTop, AImgLastRow,
    ACurrBand0, AImagePixels, AModel, APlaces, APlaceCount);
end;

{ E3-T3 W2a：行绘制唯一实现 = 单源行服务 `TRowRenderService.RenderLine`
  （行缓存键 + 回读探针 + 列映射 + token 池 + 计数器全在 `rowrender`）。
  本过程只做「视图 → 行样式」装配；DoRender 单调用点（规则 21 守护）。 }
procedure TScrollbackRenderer.PaintContentRow(AIdx, ADstRow: Integer;
  ARow0: Int64;
  var AView: array of TScrollbackViewLine; AKind: TScrollbackKind;
  AChromeDim, ACurrHalf: Boolean;
  ABuf: TBuffer; const ATheme: TRenderTheme;
  AModel: TScrollbackModel;
  const AFold: TScrollbackFoldOptions; ALeftX: Integer);
var
  LStyle: TStyle;
  LRow: TTuiRowView;
begin
  LStyle := StyleForKind(ATheme, AKind);
  LStyle := StyleForHint(ATheme, LStyle, HintOf(AView[AIdx],
    FlowFor(AModel, AView[AIdx].BlockIndex)));
  { D2：旧窗边框弱化（与 D5 摘要同色系 Soft，层级语言统一） }
  if AChromeDim then
    LStyle := ATheme.ToolResult;
  LRow := Default(TTuiRowView);
  LRow.P := PAnsiChar(AView[AIdx].Text);
  LRow.Len := System.Length(AView[AIdx].Text);
  { P2-169：块淡入不透明度按块出生毫秒逐帧取值；0 = 不淡入。 }
  LRow.Fade := AModel.BlockFade255(AView[AIdx].BlockIndex);
  if LRow.Fade > 0 then
    LRow.FadeBg := ATheme.Bg;
  if System.Length(AView[AIdx].SelRuns) > 0 then
  begin
    { 布局同构（CONTRACT §49B：TTuiSelRun 与 TScrollbackSelRun 同序同宽），
      零拷贝别名借用；行服务只在本次调用内读。 }
    LRow.SelRuns := PTuiSelRun(@AView[AIdx].SelRuns[0]);
    LRow.SelCount := System.Length(AView[AIdx].SelRuns);
    LRow.SelHash := TuiSelRunsHash(LRow.SelRuns, LRow.SelCount);
  end
  else
    LRow.SelHash := TuiSelRunsHash(nil, 0);
  LRow.Source := rsScrollback;
  LRow.SourceTag := AModel.Generation;
  LRow.Lang := AView[AIdx].Lang;
  LRow.TokGen := AModel.Generation;
  LRow.CaretByte := -1;
  LRow.TokId := TuiRowTokId(AView[AIdx].BlockIndex, AView[AIdx].LogicalLine,
    AView[AIdx].SegIdx);
  { E3-T8 围栏行：语言名可见化 + 轻 tint（tint 在行服务内作为基底，
    语言名 token 色叠其上）。 }
  LRow.Decor := [];
  if LRow.Lang = lgFenceLine then
    Include(LRow.Decor, rdFence);
  FService.RenderLine(ABuf, ADstRow, ALeftX, 0, LRow, LStyle,
    ATheme.SyntaxPalette, ATheme.Decor, False);
end;

procedure TScrollbackRenderer.PlaceImages(ABuf: TBuffer;
  var APlaces: TImagePlaceArray; APlaceCount: Integer;
  ALeftX, AColW: Integer);
var
  LI, LLR, LLC, LLX: Integer;
  LLCell: PCell;
begin
  if ABuf <> nil then
    TuiDirtyEnsure(FDirty, ABuf.Height);
  for LI := 0 to APlaceCount - 1 do
  begin
    if APlaces[LI].Half then
    begin
      LLX := ALeftX + (AColW - APlaces[LI].Cols) div 2;
      if LLX < ALeftX then
        LLX := ALeftX;
      for LLR := 0 to APlaces[LI].Rows - 1 do
      begin
        for LLC := 0 to APlaces[LI].Cols - 1 do
        begin
          LLCell := ABuf.CellAt(LLX + LLC, APlaces[LI].Top + LLR);
          if LLCell = nil then
            Continue;
          Assert(System.Length(HalfBlockGlyph) = 3);
          CellSetSymbolBytes(LLCell^, HalfBlockGlyph, 3, 1);
          with APlaces[LI].Cells[((APlaces[LI].Band0 + LLR) *
            APlaces[LI].Cols) + LLC] do
          begin
            LLCell^.Fg := RgbColor(TopR, TopG, TopB);
            LLCell^.Bg := RgbColor(BotR, BotG, BotB);
          end;
        end;
        TuiMarkDirtyFull(ABuf, FDirty, APlaces[LI].Top + LLR);
      end;
    end
    else
      Continue; { G11：像素路已统一走 DecodeHalfCached 同源缓存，不再逐
        place 重解；Half=False place 不应出现，fail-closed 跳过
        （占位文本保留，与解码失败同效果）。 }
  end;
end;

{ 围栏状态机单步：'```' 行翻转并取语言（DoRender 行循环与 SeedFence 共用同一条
  判据，两处各写一遍就会漂——上次 t13h 的 bug 正是这类漂移的结果）。 }
function FenceToggle(ALine: string; var AInFence: Boolean;
  var ALang: TLangId): Boolean;
var
  LSkip: Integer;
begin
  Result := False;
  LSkip := 1;
  while (LSkip <= System.Length(ALine)) and (ALine[LSkip] = ' ') do
    Inc(LSkip);
  if (System.Length(ALine) - LSkip + 1 < 3) or
     (System.Copy(ALine, LSkip, 3) <> '```') then
    Exit;
  Result := True;
  if AInFence then
  begin
    AInFence := False;
    ALang := lgNone;
  end
  else
  begin
    ALang := DetectFenceLanguage(System.Copy(ALine, LSkip, 60));
    AInFence := True;
  end;
end;

{ t13h：视口首行所在块的**块首**扫到该行，复现同一套状态机。
  原来每帧 `LInFence := False` 从视口首行起扫——滚进代码块中段时，开围栏的
  那几行已在视口之上，整段被判「不在围栏内」，语法高亮**整块消失**。
  投影不解释 ```（一个代码 part = 一个块），所以常见情形只扫一个块；
  扫到块首仍在围栏内说明围栏跨块，继续往前一个块。跨块是病态路径，
  但正确性优先于快路径。 }
procedure TScrollbackRenderer.SeedFence(AModel: TScrollbackModel;
  ARow0: Int64; ABlock, ARow: Integer);
var
  LBlk, LR, LN: Integer;
  LRec: TScrollbackBlock;
  LIn, LCur: Boolean;
  LL, LCurLang: TLangId;
  LGen: Int64;
  LWrap: Integer;
begin
  LGen := AModel.Generation;
  LWrap := AModel.WrapWidth;
  { G11 扩展键：世代 + 视口首行 + 块首 + 配置指纹全等 → 零重扫。 }
  if (FFenceGen = LGen) and (FFenceWrap = LWrap) and (FFenceRow0 = ARow0) and
     (FFenceBlock = ABlock) and (FFenceRow = ARow) then
  begin
    Inc(FFenceHits);
    Exit;
  end;
  { G11 滚动增量：同世代同配置同块下滚 → 从缓存状态续扫增量行 O(delta)，
    与块首全扫逐行一致（fail-closed：越界回全扫）。 }
  if (FFenceGen = LGen) and (FFenceWrap = LWrap) and
     (FFenceBlock = ABlock) and (ABlock >= 0) and
     (ABlock < AModel.BlockCount) and (FFenceRow >= 0) and (ARow > FFenceRow) then
  begin
    LRec := AModel.BlockAt(ABlock);
    if ARow <= System.Length(LRec.Lines) then
    begin
      LIn := FFenceIn;
      LL := FFenceLang;
      LCur := FFenceIn;
      LCurLang := FFenceLang;
      for LR := FFenceRow to ARow - 1 do
        if FenceToggle(LRec.Lines[LR].Chars, LIn, LL) then
        begin
          LCur := LIn;
          LCurLang := LL;
        end;
      FFenceIn := LCur;
      FFenceLang := LCurLang;
      FFenceRow0 := ARow0;
      FFenceBlock := ABlock;
      FFenceRow := ARow;
      Inc(FFenceResumes);
      Exit;
    end;
  end;
  LIn := False;
  LL := lgNone;
  LCur := False;
  LCurLang := lgNone;
  if ABlock >= 0 then
    for LBlk := ABlock downto 0 do
    begin
      LRec := AModel.BlockAt(LBlk);
      LN := System.Length(LRec.Lines);
      for LR := 0 to LN - 1 do
      begin
        if (LBlk = ABlock) and (LR >= ARow) then
          Break;
        if FenceToggle(LRec.Lines[LR].Chars, LIn, LL) then
        begin
          LCur := LIn;
          LCurLang := LL;
        end;
      end;
      if not LIn then
        Break;
    end;
  FFenceIn := LCur;
  FFenceLang := LCurLang;
  FFenceRow0 := ARow0;
  FFenceGen := AModel.Generation;
  { G11 扩展键：块首 + 配置指纹（滚动增量 resume 在后继步骤消费）。 }
  FFenceBlock := ABlock;
  FFenceRow := ARow;
  FFenceWrap := AModel.WrapWidth;
  Inc(FFenceFulls); { G11 计数探针：全扫次数 }
end;

{ G11 行 tokenize 供词（单源行服务的 `TTuiTokensInto` 面）：scrollback 行级
  分词是 (行体, 语言) 的纯函数；内容键池 / 命中计数 / 缓冲复用由行服务统一
  承担（O(1) 键查，F24）。 }
procedure TScrollbackRenderer.RowTokensInto(AP: PAnsiChar; ALen: Integer;
  ALang: TLangId; AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer;
  out ANeeded: Integer);
begin
  TokenizeLineInto(AP, ALen, ALang, AOut, ACap, ANeeded);
end;

function TScrollbackRenderer.GetTokenizeCalls: Integer;
begin
  Result := Integer(FService.Counters.TokCalls);
end;

function TScrollbackRenderer.GetTokenizeHits: Integer;
begin
  Result := Integer(FService.Counters.TokHits);
end;

constructor TScrollbackRenderer.Create;
var
  I: Integer;
begin
  inherited Create;
  FService := TRowRenderService.Create(@RowTokensInto);
  FRow0 := -1;
  FPrevRowCount := 0;
  FFlowBlock := -1;
  FHalfBlock := -1;
  FLastCount := 0;
  FLastRow0 := -1;
  FLastHashRows := 0;
  FLastHashEvals := 0;
  FFenceRow0 := -1;
  FFenceGen := -1;
  FFenceIn := False;
  FFenceLang := lgNone;
  FFenceBlock := -1;
  FFenceRow := -1;
  FFenceWrap := -1;
  FHalfDecodes := 0;
  FFenceHits := 0;
  FFenceResumes := 0;
  FFenceFulls := 0;
  { G11：半块 LRU 槽按 version 单源容量分配（空槽 BlockIndex=-1）。 }
  System.SetLength(FHalfCache, CODE888_TUI_IMAGE_LRU_CAP);
  for I := 0 to System.Length(FHalfCache) - 1 do
    FHalfCache[I].BlockIndex := -1;
  FHalfNext := 0;
end;

destructor TScrollbackRenderer.Destroy;
begin
  FService.Free;
  inherited Destroy;
end;

procedure TScrollbackRenderer.ClearCache;
var
  I: Integer;
begin
  FPrevRowCount := 0;
  FRow0 := -1;
  FHalfBlock := -1;
  FLastCount := 0;
  FLastRow0 := -1;
  FLastHashRows := 0;
  FLastHashEvals := 0;
  FFenceRow0 := -1;
  FFenceGen := -1;
  FFenceIn := False;
  FFenceLang := lgNone;
  FFenceBlock := -1;
  FFenceRow := -1;
  FFenceWrap := -1;
  FHalfDecodes := 0;
  FFenceHits := 0;
  FFenceResumes := 0;
  FFenceFulls := 0;
  { E3-T3 W2a：视图缓存作废（内容重建后首帧重建） }
  ViewCacheDrop;
  { 行槽 + token 池 + 计数器一次作废（单源：行渲染服务）。 }
  FService.InvalidateAll;
  { G11：LRU 槽重置为空（容量保持 version 单源）。 }
  if System.Length(FHalfCache) <> CODE888_TUI_IMAGE_LRU_CAP then
    System.SetLength(FHalfCache, CODE888_TUI_IMAGE_LRU_CAP);
  for I := 0 to System.Length(FHalfCache) - 1 do
    FHalfCache[I].BlockIndex := -1;
  FHalfNext := 0;
  TuiDirtyClear(FDirty);
end;

function TScrollbackRenderer.DirtyIsMarked(AY: Integer): Boolean;
begin
  Result := TuiDirtyIsMarked(FDirty, AY);
end;

procedure TScrollbackRenderer.ClearDirtyMarks;
begin
  TuiDirtyClear(FDirty);
end;

function TScrollbackRenderer.DirtySet: PTTuiDirtySet;
begin
  Result := @FDirty;
end;

function TScrollbackRenderer.MapViewRow(ARow: Integer; AGen: Int64;
  ARow0: Int64; out AAdjusted: Integer;
  out AChromeBlock: Integer): Boolean;
var
  I, LIM, LIdx: Integer;
begin
  Result := False;
  AAdjusted := ARow;
  AChromeBlock := -1;
  { 滞留过期（模型重排后未重渲 / 滚动后首行已变）→ 不映射，走旧路径。
    世代一致性经 ScrollbackCheckpointIsFrozen 单源：滞留帧整体即稳定前缀
    （stable=total=末帧行数，计数恒非负），首行比对保留。 }
  if (not ScrollbackCheckpointIsFrozen(FLastCount, FLastCount, FLastGen, AGen)) or
    (ARow0 <> FLastRow0) then
    Exit;
  { LView 不含 sticky 行；调用方 AY 含 sticky 行（滚动区系），先换算 }
  LIdx := ARow;
  if FLastSticky then
    Dec(LIdx);
  if (LIdx < 0) or (LIdx >= FLastCount) or
    (LIdx >= System.Length(FLastView)) then
    Exit;
  if FLastView[LIdx].LogicalLine = kChromeLogicalLine then
  begin
    AChromeBlock := FLastView[LIdx].BlockIndex;
    Exit(True);
  end;
  LIM := LIdx - 1;
  if LIM >= FLastCount then
    LIM := FLastCount - 1;
  { 无边框即恒等（与旧路径逐点一致，含 sticky 既有语义）；有边框扣减其数 }
  AAdjusted := ARow;
  for I := 0 to LIM do
    if FLastView[I].LogicalLine = kChromeLogicalLine then
      Dec(AAdjusted);
  Result := True;
end;

{ T4 转正：仅清滞留帧；时序已由 Render 世代通知内聚（REMOVAL_IN：无，keep） }
procedure TScrollbackRenderer.InvalidateLastView;
begin
  FLastCount := 0;
  FLastRow0 := -1;
  { E3-T3 W2a：折叠切换等非内容变更 → 视图缓存同步作废 }
  ViewCacheDrop;
end;

{ E3-T3 W2a：视图缓存键的精确比较（无哈希碰撞风险；O(折叠项数)）。
  Fold 选项的 Expanded/TreeSpans 是 managed 数组，调用方可能原地改元素，
  因此缓存侧存深拷贝快照，逐字段比较而非别名比较。 }
function SameTextSelection(const A, B: TTextSelection): Boolean;
begin
  if A.Active <> B.Active then
    Exit(False);
  { 未激活：行内不产 SelRuns（AddSelRunsToLine 首判 Active），Anchor/Head
    只是残留坐标 → 一律等价，测量帧与渲染帧才能共命中同一视图缓存。 }
  if not A.Active then
    Exit(True);
  Result := (A.Mode = B.Mode) and
    (A.Anchor.X = B.Anchor.X) and (A.Anchor.Y = B.Anchor.Y) and
    (A.Head.X = B.Head.X) and (A.Head.Y = B.Head.Y);
end;

function SameFoldOptions(const A, B: TScrollbackFoldOptions): Boolean;
var
  I: Integer;
begin
  if (A.ToolResultRows <> B.ToolResultRows) or
    (A.GroupMax <> B.GroupMax) then
    Exit(False);
  if System.Length(A.Expanded) <> System.Length(B.Expanded) then
    Exit(False);
  for I := 0 to System.Length(A.Expanded) - 1 do
    if A.Expanded[I] <> B.Expanded[I] then
      Exit(False);
  if System.Length(A.TreeSpans) <> System.Length(B.TreeSpans) then
    Exit(False);
  for I := 0 to System.Length(A.TreeSpans) - 1 do
    if (A.TreeSpans[I].BlockFrom <> B.TreeSpans[I].BlockFrom) or
      (A.TreeSpans[I].BlockTo <> B.TreeSpans[I].BlockTo) or
      (A.TreeSpans[I].Collapsed <> B.TreeSpans[I].Collapsed) or
      (A.TreeSpans[I].State <> B.TreeSpans[I].State) or
      (A.TreeSpans[I].Summary <> B.TreeSpans[I].Summary) then
      Exit(False);
  Result := True;
end;

procedure SnapshotFoldOptions(const ASrc: TScrollbackFoldOptions;
  var ADst: TScrollbackFoldOptions);
var
  I: Integer;
begin
  ADst.ToolResultRows := ASrc.ToolResultRows;
  ADst.GroupMax := ASrc.GroupMax;
  if System.Length(ADst.Expanded) <> System.Length(ASrc.Expanded) then
    System.SetLength(ADst.Expanded, System.Length(ASrc.Expanded));
  for I := 0 to System.Length(ASrc.Expanded) - 1 do
    ADst.Expanded[I] := ASrc.Expanded[I];
  if System.Length(ADst.TreeSpans) <> System.Length(ASrc.TreeSpans) then
    System.SetLength(ADst.TreeSpans, System.Length(ASrc.TreeSpans));
  for I := 0 to System.Length(ASrc.TreeSpans) - 1 do
  begin
    ADst.TreeSpans[I].BlockFrom := ASrc.TreeSpans[I].BlockFrom;
    ADst.TreeSpans[I].BlockTo := ASrc.TreeSpans[I].BlockTo;
    ADst.TreeSpans[I].Summary := ASrc.TreeSpans[I].Summary;
    ADst.TreeSpans[I].Collapsed := ASrc.TreeSpans[I].Collapsed;
    ADst.TreeSpans[I].State := ASrc.TreeSpans[I].State;
  end;
end;

function TScrollbackRenderer.MeasureViewShortfall(AModel: TScrollbackModel;
  ARow0: Int64; const AFold: TScrollbackFoldOptions;
  AHeight: Integer): Integer;
var
  LSticky: TScrollbackViewLine;
  LFull, LCount: Integer;
begin
  Result := 0;
  if AHeight <= 0 then
    Exit;
  LSticky := AModel.StickyHeader(ARow0);
  LFull := AHeight - Ord(LSticky.BlockIndex >= 0);
  if LFull <= 0 then
    Exit;
  { E3-T3 W2a：行数只由 (修订, Row0, 窗高, 折叠) 决定——选区只加 SelRuns、
    不改行数。主视图缓存键在这些维度全同时直接复用行数（稳态零重建）；
    否则经单一构建入口 EnsureView（顺带种下渲染缓存，随后 Render 直接命中）。 }
  if FViewValid and (FViewRev = AModel.Revision) and (FViewRow0 = ARow0) and
    (FViewHeight = LFull) and SameFoldOptions(FViewFold, AFold) then
    LCount := FViewCount
  else
    LCount := EnsureView(AModel, ARow0, LFull, AFold,
      Default(TTextSelection));
  Result := LFull - LCount;
  if Result < 0 then
    Result := 0;
end;

{ D2 合成边框样式通道：边框行归属窗判定（TreeSpans 根序，末元素即
  最新窗）。非末窗 + 终态 done → 弱化；末窗/失败/进行中/无归属恒亮
  （D6 默认亮）。调用方（paint 循环）以 AFold.TreeSpans 现帧为准；
  跨帧末窗翻转由行服务键的样式位感知（文本键不变仍重画）。 }
function ChromeDimmed(const ASpans: array of TTreeFoldSpan;
  ABlock: Integer): Boolean;
begin
  { G11 单源：与索引查询同一语义（SpanIndexOfBlock 首命中 + Indexed 弱化）。 }
  Result := ChromeDimmedIndexed(ASpans, SpanIndexOfBlock(ASpans, ABlock));
end;

procedure TScrollbackRenderer.Render(AModel: TScrollbackModel; ARow0: Int64;
  ABuf: TBuffer; const ATheme: TRenderTheme;
  const AFold: TScrollbackFoldOptions; AHeight: Integer = -1;
  ATopRow: Integer = 0; ALeftX: Integer = 0; AColWidth: Integer = 0);
begin
  DoRender(AModel, ARow0, ABuf, ATheme, AFold, Default(TTextSelection),
    AHeight, ATopRow, False, ALeftX, AColWidth);
end;

procedure TScrollbackRenderer.Render(AModel: TScrollbackModel; ARow0: Int64;
  ABuf: TBuffer; const ATheme: TRenderTheme;
  const AFold: TScrollbackFoldOptions;
  const ASelection: TTextSelection; AHeight: Integer = -1;
  ATopRow: Integer = 0; AImagePixels: Boolean = False;
  ALeftX: Integer = 0; AColWidth: Integer = 0);
begin
  DoRender(AModel, ARow0, ABuf, ATheme, AFold, ASelection,
    AHeight, ATopRow, AImagePixels, ALeftX, AColWidth);
end;

function TScrollbackRenderer.ViewCacheHit(AModel: TScrollbackModel;
  ARow0: Int64; AHeight: Integer;
  const AFold: TScrollbackFoldOptions;
  const ASelection: TTextSelection): Boolean;
begin
  Result := FViewValid and (FViewRev = AModel.Revision) and
    (FViewRow0 = ARow0) and (FViewHeight = AHeight) and
    SameFoldOptions(FViewFold, AFold) and
    SameTextSelection(FViewSel, ASelection);
end;

{ 视口行唯一构建入口：键命中直接复用；不中才重建并刷新 span 索引。
  列宽不参与键（视口行内容只由模型/折叠/选区决定，列宽只影响图片居中）。 }
function TScrollbackRenderer.EnsureView(AModel: TScrollbackModel;
  ARow0: Int64; AHeight: Integer; const AFold: TScrollbackFoldOptions;
  const ASelection: TTextSelection): Integer;
var
  LProf: Boolean;
  LT0: Int64;
begin
  if ViewCacheHit(AModel, ARow0, AHeight, AFold, ASelection) then
    Exit(FViewCount);
  LProf := ProfileActive;
  if LProf then
    LT0 := ProfileNowNs;
  if System.Length(FView) < AHeight then
    System.SetLength(FView, AHeight);
  FViewCount := AModel.ViewportLinesFold(ARow0, AHeight, AFold, FView,
    ASelection);
  ProfileStageMark('tui.frame.viewport-lines', LT0, LProf);
  { G11：视口块→span 索引与视图行同帧建一次（Q2；行查询 O(1)）。 }
  BuildViewportSpanIndexFromView(FView, FViewCount, AFold.TreeSpans,
    FSpanIndex);
  ProfileStageMark('tui.frame.span-index', LT0, LProf);
  ViewCacheStore(AModel, ARow0, AHeight, FViewCount, AFold, ASelection);
  Result := FViewCount;
end;

procedure TScrollbackRenderer.ViewCacheStore(AModel: TScrollbackModel;
  ARow0: Int64; AHeight, ACount: Integer;
  const AFold: TScrollbackFoldOptions;
  const ASelection: TTextSelection);
begin
  FViewCount := ACount;
  FViewRev := AModel.Revision;
  FViewRow0 := ARow0;
  FViewHeight := AHeight;
  SnapshotFoldOptions(AFold, FViewFold);
  FViewSel := ASelection;
  FViewValid := True;
end;

procedure TScrollbackRenderer.ViewCacheDrop;
begin
  FViewValid := False;
  FViewCount := 0;
end;

procedure TScrollbackRenderer.DoRender(AModel: TScrollbackModel; ARow0: Int64;
  ABuf: TBuffer; const ATheme: TRenderTheme;
  const AFold: TScrollbackFoldOptions;
  const ASelection: TTextSelection; AHeight: Integer;
  ATopRow: Integer; AImagePixels: Boolean; ALeftX, AColWidth: Integer);
var
  LView: array of TScrollbackViewLine;
  LCount, I: Integer;
  LKind: TScrollbackKind;
  LChromeDim: Boolean;             { D2：本行边框弱化（末窗翻转感知） }
  LSticky: TScrollbackViewLine;
  LDstRow: Integer;
  LInFence: Boolean;
  LStateLang: TLangId;
  LT: string;
  LImgPlaces: TImagePlaceArray;
  LPlaceCount: Integer;
  LImgBlock: Integer;
  LImgTop: Integer;
  LImgLastRow: Integer;
  { 刀 60：当前图片块首可见视图行的块相对行号（LogicalLine）；
    完全可见 = 0，滚动中 > 0 —— source-crop 源带起点 }
  LCurrBand0: Integer;
  { 当前行所在图片块处于半块像素态（buffer 真值 = ▀ 非占位空格） }
  LCurrHalf: Boolean;
  { t04：行选区哈希取值计数（每行恰一次，取值在 PaintContentRow 内单点；
    末尾投影 FLastHashEvals，门测断言用） }
  LEvals: Integer;
  { SESSION-TREE：主列绘制域（AColWidth=0 回落整 buffer 宽） }
  LColW: Integer;
  { G-34：内建剖面开关（关闭态只多一次缓存布尔读，不取时、不加锁）。 }
  LProf: Boolean;
  LProfT0: Int64;


begin
  if AHeight < 0 then
    AHeight := ABuf.Height;
  LColW := AColWidth;
  if LColW <= 0 then
    LColW := ABuf.Width - ALeftX;
  if LColW < 1 then
    LColW := 1;
  LProf := ProfileActive;
  if LProf then
    LProfT0 := ProfileNowNs;
  LSticky := AModel.StickyHeader(ARow0);
  ProfileStageMark('tui.frame.sticky', LProfT0, LProf);
  if LSticky.BlockIndex >= 0 then
  begin
    ABuf.SetString(ALeftX, ATopRow, LSticky.Text, ATheme.User);
    Dec(AHeight);
  end;
  { E3-T3 W2a：稳态帧视图缓存（内容修订/视口窗/折叠/选区全同 → 复用上帧
    视口行与 span 索引；键不中才重建并分配）。视图行与 span 索引由同一
    入口 EnsureView 产出，剖面分段也在那里落（命中帧零耗时，无需再记）。 }
  LCount := EnsureView(AModel, ARow0, AHeight, AFold, ASelection);
  LView := FView;
  { S46：滞留末帧（命中链用；含边框哨兵行；sticky 已在 LView 之外）。
    使用契约：滞留 = 最后一次 painted 帧；世代/首行失配即过期回落旧路径
    （尾部追加与流式文本不增世代，上方映射不变；fold 切换由下帧 Render
    刷新，时序内聚无需调用方手动作废）。 }
  FLastCount := LCount;
  FLastSticky := LSticky.BlockIndex >= 0;
  FLastGen := AModel.Generation;
  FLastRow0 := ARow0;
  { 滞留帧 = 本帧视图的别名（引用计数一次；逐行复制是每帧 O(视口) 无谓
    开销，且两数组内容永远一致）。 }
  FLastView := LView;
  ProfileStageMark('tui.frame.lastview', LProfT0, LProf);
  { S17b 围栏状态机：```lang 开 → 同语言 tokenize → ``` 关（跨块连续）。
    t13h：初值取**视口首行之前**的状态（SeedFence 沿块首重扫同一套判据），
    不再恒 False——滚进代码块中段时开围栏那几行已在视口之上，恒 False 会让
    整段判「不在围栏内」，语法高亮整块消失。}
  LInFence := False;
  LStateLang := lgNone;
  if LCount > 0 then
  begin
    I := 0;
    { 跳过纯视图行（span 边框/分组摘要/折叠摘要：BlockIndex<0 或
      LogicalLine<0），它们不占逻辑行、不参与围栏状态。}
    while (I < LCount) and
      ((LView[I].BlockIndex < 0) or (LView[I].LogicalLine < 0)) do
      Inc(I);
    if I < LCount then
    begin
      SeedFence(AModel, ARow0, LView[I].BlockIndex, LView[I].LogicalLine);
      LInFence := FFenceIn;
      LStateLang := FFenceLang;
    end;
  end;
  ProfileStageMark('tui.frame.fence-seed', LProfT0, LProf);
  { t04 复用证据：本帧哈希求值计数（末尾落 FLastHashEvals，门测断言用） }
  LEvals := 0;
  { 刀 23 图片块状态：无图片块时 LImgBlock 必须为 -1，否则末结算
    误触发（垃圾值 ≥ 0 会越界 BlockAt） }
  LImgBlock := -1;
  LPlaceCount := 0;

  for I := 0 to LCount - 1 do
  begin
    LDstRow := I;
    if LSticky.BlockIndex >= 0 then
      Inc(LDstRow);
    Inc(LDstRow, ATopRow);
    LT := LView[I].Text;
    { t13h：判据与 SeedFence 共用 FenceToggle 一条实现，两处各写一遍就会漂。 }
    if FenceToggle(LT, LInFence, LStateLang) then
      { E3-T8：围栏行授予显示语言 lgFenceLine——标记/语言名两段着色，
        语言名由同一 FenceToggle（DetectFenceLanguage 单源）判出。 }
      LView[I].Lang := lgFenceLine
    else if TuiIsMermaidAffordRow(AModel.BlockAt(LView[I].BlockIndex),
      LView[I].LogicalLine) then
      { 刀 39：mermaid affordance 行 → lgMermaidQuiet（标签弱化：
        TokenizeLine 产 '◇ mermaid' = tkComment = 主题 Dim；按钮 = tkText
        保持块基础色）。锚 grok mermaid_content.rs 标签 gray_dim。 }
      LView[I].Lang := lgMermaidQuiet
    else
      LView[I].Lang := LStateLang;
    LKind := AModel.BlockAt(LView[I].BlockIndex).Kind;
    { T3：图片行经 PaintImageRow（占位文本化 + LRU 解码 + 边界登记），
      非图片行遇跟踪中块则结算（SettleTrackedBlock）。零新语义。 }
    if LKind = sbImage then
      PaintImageRow(I, LDstRow, LView, AModel, AImagePixels,
        LImgBlock, LImgTop, LImgLastRow, LCurrBand0, LCurrHalf,
        LImgPlaces, LPlaceCount)
    else
    begin
      LCurrHalf := False;
      if LImgBlock >= 0 then
      begin
        SettleTrackedBlock(LImgBlock, LImgTop, LImgLastRow, LCurrBand0,
          AImagePixels, AModel, LImgPlaces, LPlaceCount);
        LImgBlock := -1;
      end;
    end;
    { D2：边框弱化位进缓存键（文本/kind/选区全同但末窗翻转 → 重画） }
    LChromeDim := (LView[I].LogicalLine = kChromeLogicalLine);
    if LChromeDim then
      if System.Length(FSpanIndex.SpanOf) = 0 then
        LChromeDim := ChromeDimmed(AFold.TreeSpans, LView[I].BlockIndex)
      else
        { G11：索引查询 O(1)（与旧逐行扫逐项一致，门测锁定）。 }
        LChromeDim := ChromeDimmedIndexed(AFold.TreeSpans,
          ViewportSpanLookup(FSpanIndex, LView[I].BlockIndex));
    { E-EDITOR2 T7/P7 双键合一：逐行判据 + 选区哈希取值 + tokenize + 绘制 +
      回填全部走 PaintContentRow 单源（单调用点；check-duplication 规则 21 守护）。 }
    PaintContentRow(I, LDstRow, ARow0, LView, LKind, LChromeDim, LCurrHalf,
      ABuf, ATheme, AModel, AFold, ALeftX);
    Inc(LEvals);
  end;
  { 视口变矮：清掉多出的旧槽位行（buffer 真值仍留上帧长视口的内容） }
  if ARow0 = FRow0 then
    for I := LCount to FPrevRowCount - 1 do
      if I < ABuf.Height then
        ABuf.SetString(ALeftX, I, '', ATheme.Agent);
  { 刀 23：末尾结算最后一块 + 放置可见图片块（见 PlaceImages：
    居中 + ▀ 直写 + 标脏；kitty 原生直传待 core P5 回接） }
  if LImgBlock >= 0 then
    SettleTrackedBlock(LImgBlock, LImgTop, LImgLastRow, LCurrBand0,
      AImagePixels, AModel, LImgPlaces, LPlaceCount);
  PlaceImages(ABuf, LImgPlaces, LPlaceCount, ALeftX, LColW);
  ProfileStageMark('tui.frame.paint', LProfT0, LProf);
  FRow0 := ARow0;
  FPrevRowCount := LCount;
  FLastHashRows := LCount;
  FLastHashEvals := LEvals;
end;

{ 目标 buffer 行当前文本是否与期望一致（换 buffer/外部改写时缓存自动失效）—零分配路径：直比 Glyph.Len/Bytes，避免 CellGlyphAsString+Copy 的每字符临时串 }
end.
