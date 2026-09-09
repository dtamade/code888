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
  nextpas.core.text.grapheme,
  code888.tui.scrollback,
  code888.tui.scrollback.types,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.blockrender,
  code888.tui.img,
  code888.tui.theme,
  code888.tui.dirty;

type
  { 按块 Kind 的样式表 + 行特征样式（VIEWS.md §2.2 diff/header/note） }
  TRenderTheme = record
    User: TStyle;
    Agent: TStyle;
    ToolCall: TStyle;
    ToolResult: TStyle;
    Error: TStyle;
    System: TStyle;
    DiffAdd: TStyle;
    DiffDel: TStyle;
    DiffInfo: TStyle;
    SyntaxPalette: array[TTuiTokenKind] of TColor;  { S17b token 分色 }
  end;

  { 增量视口渲染器：只重写变化行 }
  TScrollbackRenderer = class
  private
    FCacheText: array of string;
    FCacheKind: array of TScrollbackKind;
    FCacheSelHash: array of QWord;     { 选区键哈希：零分配替代 RunsKey 字符串 }
    FCacheDim: array of Boolean;       { D2：边框弱化位（末窗翻转文本不变仍重画） }
    FCacheCount: Integer;
    FRow0: Int64;
    FFlowBlock: Integer;               { 行流缓存对应块；-1 无效 }
    FFlow: TBlockRenderLineArray;
    FColMap: array of Integer;         { WriteRow 列映射复用池：按需扩容、行间复用 }
    { S46：末帧视图行滞留（命中链扣减边框行；滚动区相对行 → LView 下标，
      sticky 行已剔除；逐帧覆盖，无渲染则 FLastCount = 0）。 }
    FLastView: array of TScrollbackViewLine;
    FLastCount: Integer;
    FLastSticky: Boolean;            { 滞留帧含 sticky 首行（下标换算用） }
    FLastGen: Int64;                 { 滞留帧模型世代（失配即过期，不映射） }
    FLastRow0: Int64;                { 滞留帧视口首行（滚动后失配，不映射） }
    { 刀 55：半块像素解码缓存（单槽按块索引；ipHalfBlock 协议时
      每帧行循环命中同一图片块不重复解码） }
    FHalfBlock: Integer;               { 已解码块索引；-1 无效 }
    FHalfValid: Boolean;               { 解码+缩放成功 }
    FHalfCols: Integer;                { cell 网格宽 }
    FHalfRows: Integer;                { cell 网格高 }
    FHalfCells: TTuiHalfCells;         { 行序 fg/bg 颜色对 }
    function FlowFor(AModel: TScrollbackModel; ABlock: Integer):
      TBlockRenderLineArray;
    function RowTextEquals(ABuf: TBuffer; ARow: Integer; const AText: string): Boolean;
    procedure WriteRow(ABuf: TBuffer; ARow: Integer; const AView: TScrollbackViewLine;
      const ABase: TStyle; const ASyntax: array of TColor);
  public
    constructor Create;
    destructor Destroy; override;

    { 渲染视口 [ARow0, ARow0+AHeight) 到 ABuf 从 ATopRow 起的 AHeight 行。
      AHeight 缺省 = 整个 buffer 高（三区布局下滚动区 < 全屏，由 session 指定）。
      AFold 折叠选项；sticky 头存在时首行 = sticky 行、内容下移一行。 }
    procedure Render(AModel: TScrollbackModel; ARow0: Int64;
      ABuf: TBuffer; const ATheme: TRenderTheme;
      const AFold: TScrollbackFoldOptions; AHeight: Integer = -1;
      ATopRow: Integer = 0);

    { 带选区（S13b）：随模型产出的行内 SelRuns 反色覆盖。
      AImagePixels：终端支持 kitty f=100（图片块占位行=空格 + 放置像素；
      False → 元数据文本降级）。 }
    procedure RenderSel(AModel: TScrollbackModel; ARow0: Int64;
      ABuf: TBuffer; const ATheme: TRenderTheme;
      const AFold: TScrollbackFoldOptions;
      const ASelection: TTextSelection; AHeight: Integer = -1;
      ATopRow: Integer = 0; AImagePixels: Boolean = False);

    { S46：滚动区相对行 → 末帧映射。True = 滞留可用；AChromeBlock >= 0 命中
      边框行（归属块，AAdjusted 无效），否则 AAdjusted = 该行减其上方边框行数。
      世代/首行失配（滞留帧过期）→ False，走旧路径。 }
    function MapViewRow(ARow: Integer; AGen: Int64; ARow0: Int64;
      out AAdjusted: Integer; out AChromeBlock: Integer): Boolean;
    { S46：作废滞留（fold 切换等非模型变更；重渲后自然刷新）。 }
    procedure InvalidateLastView;
    { S46：跟随收敛测量——只走行映射（不画、不碰滞留）：返回满帧短缺行数
      （sticky 占 1 行已扣；>0 即走到模型尾，锚点过头）。调用方回扣锚点
      至多 3 轮后只画一次（同 buffer 多次重绘会留短盖长的残边，
      WriteRow 只画文本列不扫尾）。 }
    function MeasureViewShortfall(AModel: TScrollbackModel; ARow0: Int64;
      const AFold: TScrollbackFoldOptions; AHeight: Integer): Integer;

    procedure ClearCache;
  end;

{ 六种块样式（经 core.tui 构建；Error 用主题 Err 色） }
function DefaultRenderTheme(const T: TTuiTheme): TRenderTheme;

{ 按块 Kind 取样式 }
function StyleForKind(const ATheme: TRenderTheme; AKind: TScrollbackKind): TStyle;

{ 反色：交换前景/背景（选区/命中高亮用） }
function StyleInverted(const A: TStyle): TStyle;

{ 选区区间哈希（纯函数；行选区缓存键。实现委托 core checksum.fnv64
  增量步进，零堆分配；仅缓存比较用，值不落盘不跨进程比较） }
function SelRunsHash(const ARuns: array of TScrollbackSelRun): QWord;

implementation

uses
  nextpas.core.checksum.fnv64;

function DefaultRenderTheme(const T: TTuiTheme): TRenderTheme;
begin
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

{ 图片放置候选（sbImage 块可见行带收集；循环末统一放置：
  kitty=PlaceImageEncoded 源带裁剪、ipHalfBlock=直写可见带 ▀ 色块 cell） }
const
  { ▀ U+2580 UPPER HALF BLOCK（UTF-8 三字节）；fg=上像素 bg=下像素。
    须保持 Byte 数组类型布局（untyped 形参按字节读）。
    布局断言见半块放置点（元素类型/数量一变即错位）。 }
  HalfBlockGlyph: array[0..2] of Byte = ($E2, $96, $80);

type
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

{ 选区区间哈希（委托 core checksum.fnv64 单源；空数组返回偏移值，
  语义同 core；区间/数量变化必重写——门测 TestSelRunsHash 锁定） }
function SelRunsHash(const ARuns: array of TScrollbackSelRun): QWord;
var
  I: Integer;
  N: SizeInt;
begin
  Result := FNV1A64_OFFSET;
  if System.Length(ARuns) = 0 then
    Exit; { 空输入返回偏移值，语义同 core Fnv1a64OfBytes(nil) }
  for I := 0 to System.Length(ARuns) - 1 do
  begin
    Result := Fnv1a64Update(Result, @ARuns[I].ColFrom, SizeOf(ARuns[I].ColFrom));
    Result := Fnv1a64Update(Result, @ARuns[I].ColTo, SizeOf(ARuns[I].ColTo));
  end;
  N := System.Length(ARuns);
  Result := Fnv1a64Update(Result, @N, SizeOf(N));
end;

{ 行内列数（宽字符感知；选区区间转字节切片用） }
function ColumnCountOf(const AText: string): Integer;
var
  LPos: Integer;
  LGR: TGraphemeResult;
begin
  Result := 0;
  LPos := 0;
  while LPos < System.Length(AText) do
  begin
    LGR := GraphemeNext(PByte(AText) + LPos, System.Length(AText) - LPos);
    if LGR.ByteLen <= 0 then
      Break;
    Inc(LPos, LGR.ByteLen);
    Inc(Result, LGR.Width);
  end;
end;

{ 反色：交换前景/背景（unset 保留原值，视觉可接受） }
function StyleInverted(const A: TStyle): TStyle;
begin
  Result := A;
  Result.Fg := A.Bg;
  Result.Bg := A.Fg;
end;

constructor TScrollbackRenderer.Create;
begin
  inherited Create;
  FRow0 := -1;
  FCacheCount := 0;
  FFlowBlock := -1;
  FHalfBlock := -1;
  FLastCount := 0;
  FLastRow0 := -1;
end;

destructor TScrollbackRenderer.Destroy;
begin
  inherited Destroy;
end;

procedure TScrollbackRenderer.ClearCache;
begin
  FCacheCount := 0;
  FRow0 := -1;
  FHalfBlock := -1;
  FLastCount := 0;
  FLastRow0 := -1;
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
  { 滞留过期（模型重排后未重渲 / 滚动后首行已变）→ 不映射，走旧路径 }
  if (AGen <> FLastGen) or (ARow0 <> FLastRow0) then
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

{ S46：fold 切换不增模型世代，滞留必须手动作废，否则同帧点击误映射 }
procedure TScrollbackRenderer.InvalidateLastView;
begin
  FLastCount := 0;
  FLastRow0 := -1;
end;

function TScrollbackRenderer.MeasureViewShortfall(AModel: TScrollbackModel;
  ARow0: Int64; const AFold: TScrollbackFoldOptions;
  AHeight: Integer): Integer;
var
  LView: array of TScrollbackViewLine;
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
  SetLength(LView, LFull);
  LCount := AModel.ViewportLinesFold(ARow0, LFull, AFold, LView,
    Default(TTextSelection));
  Result := LFull - LCount;
  if Result < 0 then
    Result := 0;
end;

{ D2 合成边框样式通道：边框行归属窗判定（TreeSpans 根序，末元素即
  最新窗）。非末窗 + 终态 done → 弱化；末窗/失败/进行中/无归属恒亮
  （D6 默认亮）。调用方（paint 循环）以 AFold.TreeSpans 现帧为准；
  跨帧末窗翻转由 FCacheDim 列感知（文本键不变仍重画）。 }
function ChromeDimmed(const ASpans: array of TTreeFoldSpan;
  ABlock: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to System.Length(ASpans) - 1 do
    if (ABlock >= ASpans[I].BlockFrom) and (ABlock <= ASpans[I].BlockTo) then
    begin
      Result := (I <> System.High(ASpans)) and (ASpans[I].State = rsDone);
      Exit;
    end;
end;

procedure TScrollbackRenderer.Render(AModel: TScrollbackModel; ARow0: Int64;
  ABuf: TBuffer; const ATheme: TRenderTheme;
  const AFold: TScrollbackFoldOptions; AHeight: Integer = -1;
  ATopRow: Integer = 0);
begin
  RenderSel(AModel, ARow0, ABuf, ATheme, AFold, Default(TTextSelection),
    AHeight, ATopRow);
end;

procedure TScrollbackRenderer.RenderSel(AModel: TScrollbackModel; ARow0: Int64;
  ABuf: TBuffer; const ATheme: TRenderTheme;
  const AFold: TScrollbackFoldOptions;
  const ASelection: TTextSelection; AHeight: Integer = -1;
  ATopRow: Integer = 0; AImagePixels: Boolean = False);
var
  LView: array of TScrollbackViewLine;
  LCount, I: Integer;
  LKind: TScrollbackKind;
  LStyle: TStyle;
  LSame: Boolean;
  LChromeDim: Boolean;             { D2：本行边框弱化（末窗翻转感知） }
  LSticky: TScrollbackViewLine;
  LDstRow: Integer;
  LInFence: Boolean;
  LStateLang: TLangId;
  LT: string;
  LSkip: Integer;
  LImgPlaces: array of TImagePlaceRec;
  LPlaceCount: Integer;
  LImgBlock: Integer;
  LImgTop: Integer;
  LImgLastRow: Integer;
  { 刀 60：当前图片块首可见视图行的块相对行号（LogicalLine）；
    完全可见 = 0，滚动中 > 0 —— source-crop 源带起点 }
  LCurrBand0: Integer;
  LX: Integer;
  LR, LC: Integer;
  LCellPtr: PCell;
  LImg: TScrollbackImage;
  { 当前行所在图片块处于半块像素态（buffer 真值 = ▀ 非占位空格） }
  LCurrHalf: Boolean;

  { 结算当前图片块：完全可见整图放置（零回归）；部分可见（滚动中）
    刀 60 source-crop——按块内可见 cell 行带裁剪：kitty 发源像素带
    （x/y/w/h），半块写可见行带的 cell 子矩阵。载荷按协议二选一：
    kitty=原始 PNG 字节直传、ipHalfBlock=半块 cell 矩阵 }
  procedure SettlePlace;
  var
    LImgData: TScrollbackImage;
    LVis, LBand0, LPixY0, LPixY1: Integer;
    LCap: Integer;
  begin
    if LImgBlock < 0 then
      Exit;
    LImgData := AModel.BlockAt(LImgBlock).Image;
    if (not LImgData.Meta.Valid) or (LImgData.FitCols <= 0) then
      Exit;
    LVis := LImgLastRow - LImgTop + 1;
    if (LVis <= 0) or (LVis > LImgData.FitRows) then
      Exit;
    if (not AImagePixels) and (not FHalfValid) then
      Exit;
    { 可见带 = 块内 cell 行区间 [LCurBand0 .. LCurBand0+LVis-1]
      （块相对行号 = 视图行 LogicalLine；滚动中首行 > 0 或尾行 <
      FitRows-1 即部分可见） }
    if LCurrBand0 < 0 then
      LCurrBand0 := 0;
    LBand0 := LCurrBand0;
    LCap := System.Length(LImgPlaces);
    if LPlaceCount >= LCap then
    begin
      if LCap = 0 then LCap := 4 else LCap := LCap * 2;
      System.SetLength(LImgPlaces, LCap);
    end;
    LImgPlaces[LPlaceCount].Top := LImgTop;
    LImgPlaces[LPlaceCount].Rows := LVis;
    LImgPlaces[LPlaceCount].Meta := LImgData.Meta;
    LImgPlaces[LPlaceCount].Band0 := LBand0;
    if (LBand0 > 0) or (LBand0 + LVis < LImgData.FitRows) then
    begin
      LPixY0 := LBand0 * LImgData.Meta.Height div LImgData.FitRows;
      LPixY1 := (LBand0 + LVis) * LImgData.Meta.Height div
        LImgData.FitRows;
      LImgPlaces[LPlaceCount].SrcY := LPixY0;
      LImgPlaces[LPlaceCount].SrcH := LPixY1 - LPixY0;
      if LImgPlaces[LPlaceCount].SrcH < 1 then
        LImgPlaces[LPlaceCount].SrcH := 1;
    end
    else
    begin
      LImgPlaces[LPlaceCount].SrcY := 0;
      LImgPlaces[LPlaceCount].SrcH := 0;
    end;
    if AImagePixels then
    begin
      LImgPlaces[LPlaceCount].Half := False;
      LImgPlaces[LPlaceCount].Cols := LImgData.FitCols;
      LImgPlaces[LPlaceCount].Bytes := LImgData.Bytes;
    end
    else
    begin
      LImgPlaces[LPlaceCount].Half := True;
      LImgPlaces[LPlaceCount].Cols := FHalfCols;
      { Rows 保持公共值 = 可见行带高（Band0 起源行偏移取子矩阵）；
        刀 60 前恒等于 FHalfRows（完全可见才收集） }
      LImgPlaces[LPlaceCount].Cells := FHalfCells;
    end;
    Inc(LPlaceCount);
  end;

begin
  if AHeight < 0 then
    AHeight := ABuf.Height;
  LSticky := AModel.StickyHeader(ARow0);
  if LSticky.BlockIndex >= 0 then
  begin
    ABuf.SetString(0, ATopRow, LSticky.Text, ATheme.User);
    Dec(AHeight);
  end;
  LCount := AHeight;
  SetLength(LView, LCount);
  LCount := AModel.ViewportLinesFold(ARow0, LCount, AFold, LView, ASelection);
  { S46：滞留末帧（命中链用；含边框哨兵行；sticky 已在 LView 之外）。
    使用契约：滞留 = 最后一次 painted 帧；世代/首行失配即过期回落旧路径
    （尾部追加与流式文本不增世代，上方映射不变；fold 切换由调用方显式
    InvalidateLastView）。 }
  FLastCount := LCount;
  FLastSticky := LSticky.BlockIndex >= 0;
  FLastGen := AModel.Generation;
  FLastRow0 := ARow0;
  if System.Length(FLastView) < LCount then
    System.SetLength(FLastView, LCount);
  for I := 0 to LCount - 1 do
    FLastView[I] := LView[I];
  if LCount > System.Length(FCacheText) then
  begin
    SetLength(FCacheText, LCount);
    SetLength(FCacheKind, LCount);
    SetLength(FCacheSelHash, LCount);
    SetLength(FCacheDim, LCount);
  end;
  { S17b 围栏状态机：```lang 开 → 同语言 tokenize → ``` 关（跨块连续）}
  LInFence := False;
  LStateLang := lgNone;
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
    LSkip := 1;
    while (LSkip <= System.Length(LT)) and (LT[LSkip] = ' ') do
      Inc(LSkip);
    if (System.Length(LT) - LSkip + 1 >= 3) and
      (System.Copy(LT, LSkip, 3) = '```') then
    begin
      if LInFence then
      begin
        LInFence := False;
        LStateLang := lgNone;
      end
      else
      begin
        LStateLang := DetectFenceLanguage(System.Copy(LT, LSkip, 60));
        LInFence := True;
      end;
      LView[I].Lang := lgNone;
    end
    else if TuiIsMermaidAffordRow(AModel.BlockAt(LView[I].BlockIndex),
      LView[I].LogicalLine) then
      { 刀 39：mermaid affordance 行 → lgMermaidQuiet（标签弱化：
        TokenizeLine 产 '◇ mermaid' = tkComment = 主题 Dim；按钮 = tkText
        保持块基础色）。锚 grok mermaid_content.rs 标签 gray_dim。 }
      LView[I].Lang := lgMermaidQuiet
    else
      LView[I].Lang := LStateLang;
    LKind := AModel.BlockAt(LView[I].BlockIndex).Kind;
    LCurrHalf := False;
    { 刀 23 图片块：占位行文本化（像素模式=空格；降级=首行元数据）；
      可见行带收集到放置列表（循环末统一 PlaceImageEncoded，图片挂屏
      时 core EndFrame 负责传输/放置）。刀 60：部分可见 → 源带裁剪
      放置（kitty x/y/w/h；半块写可见行带），不再等滚动稳定 }
    if LKind = sbImage then
    begin
      LImg := AModel.BlockAt(LView[I].BlockIndex).Image;
      if LImg.FitCols > 0 then
      begin
        { 刀 55：ipHalfBlock 半块解码（单槽缓存，块切换时重解；
          成功 → 占位空格走像素路径，失败 → 保持元数据降级） }
        if (not AImagePixels) and (FHalfBlock <> LView[I].BlockIndex) then
        begin
          FHalfBlock := LView[I].BlockIndex;
          FHalfValid := TuiImageHalfBlockFromPng(LImg.Bytes,
            kTuiImageMaxCols, kTuiImageMaxRows,
            FHalfCols, FHalfRows, FHalfCells);
        end;
        if AImagePixels or ((not AImagePixels) and FHalfValid) then
        begin
          LView[I].Text := ' ';
          { ipHalfBlock 成功 → 本行 buffer 真值是 ▀ 色块（循环末直写） }
          LCurrHalf := not AImagePixels;
        end
        else if (LView[I].LogicalLine = 0) and (LView[I].SegIdx = 0) then
          LView[I].Text := TuiImageMetaLine(LImg.Meta.Mime,
            LImg.Meta.Width, LImg.Meta.Height, LImg.Meta.ByteLen)
        else
          LView[I].Text := ' ';
      end
      else if (LView[I].LogicalLine = 0) and (LView[I].SegIdx = 0) then
        LView[I].Text := TuiImageMetaLine(LImg.Meta.Mime,
          LImg.Meta.Width, LImg.Meta.Height, LImg.Meta.ByteLen);
      { 块边界：LogicalLine=0 = 新块标记；刀 60——滚动中段进入块时
        首可见行 LogicalLine > 0 且与当前跟踪块不同（或尚未跟踪），
        同样需要登记，否则部分可见裁剪无从收集 }
      if (LView[I].LogicalLine = 0) or
         (LImgBlock <> LView[I].BlockIndex) then
      begin
        if LImgBlock >= 0 then
          SettlePlace;
        LImgBlock := LView[I].BlockIndex;
        LImgTop := LDstRow;
        LCurrBand0 := LView[I].LogicalLine;
      end;
      LImgLastRow := LDstRow;
    end
    else if LImgBlock >= 0 then
    begin
      SettlePlace;
      LImgBlock := -1;
    end;
    { 刀 55：半块像素行豁免 RowTextEquals——buffer 真值是 ▀ 色块而非
      占位空格，文本比较恒假 → 每帧假阳性 SetString（先写空格再被
      cells 覆盖）。缓存字段相等即视为稳定，cells 由循环末每帧重画 }
    { D2：边框弱化位进缓存键（文本/kind/选区全同但末窗翻转 → 重画） }
    LChromeDim := (LView[I].LogicalLine = kChromeLogicalLine) and
      ChromeDimmed(AFold.TreeSpans, LView[I].BlockIndex);
    if LCurrHalf then
      LSame := (ARow0 = FRow0) and (I < FCacheCount) and
        (FCacheText[I] = LView[I].Text) and (FCacheKind[I] = LKind) and
        (FCacheSelHash[I] = SelRunsHash(LView[I].SelRuns)) and
        (FCacheDim[I] = LChromeDim)
    else
      LSame := (ARow0 = FRow0) and (I < FCacheCount) and
        (FCacheText[I] = LView[I].Text) and (FCacheKind[I] = LKind) and
        (FCacheSelHash[I] = SelRunsHash(LView[I].SelRuns)) and
        (FCacheDim[I] = LChromeDim) and
        RowTextEquals(ABuf, LDstRow, LView[I].Text);
    if not LSame then
    begin
      LStyle := StyleForKind(ATheme, LKind);
      LStyle := StyleForHint(ATheme, LStyle, HintOf(LView[I], FlowFor(AModel,
        LView[I].BlockIndex)));
      { D2：旧窗边框弱化（与 D5 摘要同色系 Soft，层级语言统一） }
      if LChromeDim then
        LStyle := ATheme.ToolResult;
      if LView[I].Lang <> lgNone then
        LView[I].Tokens := TokenizeLine(LView[I].Text, LView[I].Lang)
      else
        SetLength(LView[I].Tokens, 0);
      WriteRow(ABuf, LDstRow, LView[I], LStyle, ATheme.SyntaxPalette);
      if I < System.Length(FCacheText) then
        FCacheText[I] := LView[I].Text;
      if I < System.Length(FCacheKind) then
        FCacheKind[I] := LKind;
      if I < System.Length(FCacheSelHash) then
        FCacheSelHash[I] := SelRunsHash(LView[I].SelRuns);
      if I < System.Length(FCacheDim) then
        FCacheDim[I] := LChromeDim;
    end;
  end;
  { 视口变矮：清掉多出的旧槽位行 }
  if ARow0 = FRow0 then
    for I := LCount to FCacheCount - 1 do
    begin
      if I < System.Length(FCacheText) then
      begin
        ABuf.SetString(0, I, '', ATheme.Agent);
        FCacheText[I] := '';
      end;
    end;
  { 刀 23：末尾结算最后一块 + 放置可见图片块（居中于 buffer 宽；
    kitty 数据直传 f=100 + 刀 60 源带裁剪；刀 55 ipHalfBlock 直写 ▀
    真彩色块 cell） }
  if LImgBlock >= 0 then
    SettlePlace;
  for I := 0 to LPlaceCount - 1 do
  begin
    if LImgPlaces[I].Half then
    begin
      LX := (Integer(ABuf.Width) - LImgPlaces[I].Cols) div 2;
      if LX < 0 then
        LX := 0;
      for LR := 0 to LImgPlaces[I].Rows - 1 do
      begin
        for LC := 0 to LImgPlaces[I].Cols - 1 do
        begin
          LCellPtr := ABuf.CellAt(LX + LC, LImgPlaces[I].Top + LR);
          if LCellPtr = nil then
            Continue;
          { ▀ U+2580（UTF-8 三字节）；fg=上像素 bg=下像素 }
          Assert(System.Length(HalfBlockGlyph) = 3);
          CellSetSymbolBytes(LCellPtr^, HalfBlockGlyph, 3, 1);
          with LImgPlaces[I].Cells[((LImgPlaces[I].Band0 + LR) *
            LImgPlaces[I].Cols) + LC] do
          begin
            LCellPtr^.Fg := RgbColor(TopR, TopG, TopB);
            LCellPtr^.Bg := RgbColor(BotR, BotG, BotB);
          end;
        end;
        { 直写绕过 SetString → 手动标脏（core DiffInto 未脏行跳过；
          MarkRowDirty 是 private，走公开 DirtyRows 位图） }
        TuiMarkDirty(ABuf, LImgPlaces[I].Top + LR);
      end;
    end
    else
    begin
      LX := (Integer(ABuf.Width) - LImgPlaces[I].Cols) div 2;
      if LX < 0 then
        LX := 0;
      { 刀 60：SrcH>0 = 部分可见源带（kitty x/y/w/h 裁剪放置）；
        SrcH=0 = 整图（core 侧零回归） }
      ABuf.PlaceImageEncoded(LImgPlaces[I].Meta.Hash,
        TRect.Make(LX, LImgPlaces[I].Top,
          LImgPlaces[I].Cols, LImgPlaces[I].Rows),
        @LImgPlaces[I].Bytes[0],
        LImgPlaces[I].Meta.ByteLen,
        LImgPlaces[I].Meta.Width, LImgPlaces[I].Meta.Height,
        0, LImgPlaces[I].SrcY,
        LImgPlaces[I].Meta.Width, LImgPlaces[I].SrcH);
    end;
  end;
  FRow0 := ARow0;
  FCacheCount := LCount;
end;

{ 基础样式段写入：有 token 流时按 token 分色（选区反色优先于语法色，UX §5）—零拷贝：视图切片+预计算列映射，避免 Copy+重复 ColumnCountOf O(n²)；FColMap 行间复用零额外分配 }
procedure TScrollbackRenderer.WriteRow(ABuf: TBuffer; ARow: Integer;
  const AView: TScrollbackViewLine; const ABase: TStyle;
  const ASyntax: array of TColor);
var
  I, LCol, LColTo, LByteCur, LByteTo: Integer;
  LRun: TScrollbackSelRun;
  LTokI, LTokFrom, LTokTo: Integer;
  LStyle: TStyle;
  LEnd: Integer;
  LText: AnsiString;
  LLen, LPos, LWidth: Integer;
  LGR: TGraphemeResult;
  LTokByteFrom, LTokByteLen, LSegEndByte: Integer;
  function ByteToCol(AB: Integer): Integer; inline;
  begin
    if AB <= 0 then Exit(0);
    if AB >= LLen then Exit(LEnd);
    Result := FColMap[AB];
  end;
  function ColToByte(AC: Integer): Integer; inline;
  var
    Lo, Hi, Mid: Integer;
  begin
    if AC <= 0 then Exit(0);
    if AC >= LEnd then Exit(LLen);
    Lo := 0; Hi := LLen;
    while Lo < Hi do
    begin
      Mid := (Lo + Hi + 1) div 2;
      if FColMap[Mid] <= AC then Lo := Mid else Hi := Mid - 1;
    end;
    Result := Lo;
  end;
begin
  LText := AView.Text;
  LLen := System.Length(LText);
  if System.Length(FColMap) < LLen + 1 then
    SetLength(FColMap, LLen + 1);
  LPos := 0; LWidth := 0;
  if LLen >= 0 then FColMap[0] := 0;
  while LPos < LLen do
  begin
    LGR := GraphemeNext(PByte(LText) + LPos, LLen - LPos);
    if LGR.ByteLen <= 0 then LGR.ByteLen := 1;
    if LGR.Width < 0 then LGR.Width := 0;
    for I := 1 to LGR.ByteLen do
      if LPos + I <= LLen then
        FColMap[LPos + I] := LWidth + LGR.Width;
    Inc(LPos, LGR.ByteLen);
    Inc(LWidth, LGR.Width);
  end;
  LEnd := LWidth;
  if System.Length(AView.SelRuns) = 0 then
  begin
    LByteCur := 0;
    LTokI := 0;
    LCol := 0;
    while LCol < LEnd do
    begin
      while LTokI < System.Length(AView.Tokens) do
      begin
        LTokByteFrom := AView.Tokens[LTokI].ByteFrom;
        LTokByteLen := AView.Tokens[LTokI].ByteLen;
        if LTokByteFrom < 0 then LTokByteFrom := 0;
        if LTokByteFrom > LLen then LTokByteFrom := LLen;
        if LTokByteLen < 0 then LTokByteLen := 0;
        if LTokByteFrom + LTokByteLen > LLen then LTokByteLen := LLen - LTokByteFrom;
        LTokTo := ByteToCol(LTokByteFrom + LTokByteLen);
        if LTokTo > LCol then Break;
        Inc(LTokI);
      end;
      if LTokI >= System.Length(AView.Tokens) then
      begin
        if LByteCur < LLen then
          ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LLen - LByteCur, MaxInt, ABase);
        Break;
      end;
      LTokByteFrom := AView.Tokens[LTokI].ByteFrom;
      LTokByteLen := AView.Tokens[LTokI].ByteLen;
      if LTokByteFrom < 0 then LTokByteFrom := 0;
      if LTokByteFrom > LLen then LTokByteFrom := LLen;
      if LTokByteLen < 0 then LTokByteLen := 0;
      if LTokByteFrom + LTokByteLen > LLen then LTokByteLen := LLen - LTokByteFrom;
      LTokFrom := ByteToCol(LTokByteFrom);
      LTokTo := ByteToCol(LTokByteFrom + LTokByteLen);
      if LTokFrom >= LEnd then
      begin
        if LByteCur < LLen then
          ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LLen - LByteCur, MaxInt, ABase);
        Break;
      end;
      if LTokFrom > LCol then
      begin
        LByteTo := LTokByteFrom;
        if LByteTo > LByteCur then
          ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LByteTo - LByteCur, MaxInt, ABase);
        LCol := LTokFrom;
        LByteCur := LByteTo;
      end;
      if LTokTo > LEnd then LTokTo := LEnd;
      LSegEndByte := LTokByteFrom + LTokByteLen;
      if LSegEndByte > LLen then LSegEndByte := LLen;
      if LTokFrom < LCol then
      begin
        // 续段：已在 token 内，LByteCur 已对齐 LCol
        if LSegEndByte > LByteCur then
        begin
          if AView.Tokens[LTokI].Kind = tkText then LStyle := ABase
          else begin LStyle := ABase; if Ord(AView.Tokens[LTokI].Kind) < System.Length(ASyntax) then LStyle.Fg := ASyntax[Ord(AView.Tokens[LTokI].Kind)]; end;
          ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LSegEndByte - LByteCur, MaxInt, LStyle);
        end;
        LCol := LTokTo;
        LByteCur := LSegEndByte;
      end
      else
      begin
        if LSegEndByte > LByteCur then
        begin
          if AView.Tokens[LTokI].Kind = tkText then LStyle := ABase
          else begin LStyle := ABase; if Ord(AView.Tokens[LTokI].Kind) < System.Length(ASyntax) then LStyle.Fg := ASyntax[Ord(AView.Tokens[LTokI].Kind)]; end;
          ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LSegEndByte - LByteCur, MaxInt, LStyle);
        end;
        LCol := LTokTo;
        LByteCur := LSegEndByte;
      end;
      Inc(LTokI);
    end;
    Exit;
  end;
  LCol := 0;
  LByteCur := 0;
  for I := 0 to System.Length(AView.SelRuns) - 1 do
  begin
    LRun := AView.SelRuns[I];
    if LRun.ColFrom > LCol then
    begin
      LByteTo := ColToByte(LRun.ColFrom);
      if LByteTo > LByteCur then
        ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LByteTo - LByteCur, MaxInt, ABase);
      LCol := LRun.ColFrom;
      LByteCur := LByteTo;
      if LCol >= LEnd then Break;
    end;
    LColTo := LRun.ColTo;
    if LColTo > LEnd then LColTo := LEnd;
    LByteTo := ColToByte(LColTo);
    if LByteTo > LByteCur then
      ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LByteTo - LByteCur, MaxInt, StyleInverted(ABase));
    LCol := LColTo;
    LByteCur := LByteTo;
    if LCol >= LEnd then Break;
  end;
  if LCol < LEnd then
    if LByteCur < LLen then
      ABuf.SetStringP(LCol, ARow, PAnsiChar(@LText[LByteCur+1]), LLen - LByteCur, MaxInt, ABase);
end;

{ 目标 buffer 行当前文本是否与期望一致（换 buffer/外部改写时缓存自动失效）—零分配路径：直比 Glyph.Len/Bytes，避免 CellGlyphAsString+Copy 的每字符临时串 }
function TScrollbackRenderer.RowTextEquals(ABuf: TBuffer; ARow: Integer;
  const AText: string): Boolean;
var
  LPos: Integer;
  LCell: PCell;
begin
  if ARow >= ABuf.Height then
    Exit(False);
  for LPos := 0 to System.Length(AText) - 1 do
  begin
    LCell := ABuf.CellAt(LPos, ARow);
    if (LCell^.Glyph.Len <> 1) or (LCell^.Glyph.Bytes[0] <> Byte(AText[LPos + 1])) then
      Exit(False);
  end;
  Result := True;
end;

end.
