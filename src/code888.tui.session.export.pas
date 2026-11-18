unit code888.tui.session.export;

{**
 * 模态导出载荷纯函数单源（session 瘦身第二刀）。
 *
 * ModalCopyPayload / ModalExportPayload / 根定位均由只读树 + 只读模型
 * 派生：无状态、无资源持有，const 树/串零拷贝只读，坏参收敛空值。
 * session 仅薄转发保门测面。
 *
 * 对照 codex processor 下沉、opencode 会话域拆分、grok-build 单关注点
 * 文件粒度，取小纯域独立；拒 Effect DI/Store 大改。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  code888.version,
  code888.tui.tree,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types;

const
  { 模态动作名表（S39 增「locate ✗」、S43 增「search」、S44 增「diff」、
    FH-D2-① 增「fork」+「xdiff」（会话级前置，locate/diff 殿后）；
    P3-bptui 增「breakpoint」@4（fold 后内容组相邻，恒显；close 后移）；
    无失败/单根尾部连续隐藏——循环用 ModalActCount；RenderModal 对话段
    经 ModalActionText 消费，单源此处）。 }
  SessionModalActionNames: array[0..CODE888_TUI_MODAL_ACT_COUNT - 1] of string =
    ('copy', 'export', 'search', 'fold', 'breakpoint', 'close', 'fork', 'xdiff', 'locate ✗', 'diff');

{ 子树根定位（Nodes 下标；ARootId 匹配；-1 = 无）。 }
function SessionExportRootNode(const ATree: TResponseTree;
  const ARootId: string): Integer;
{ 块 → 拼接其所有逻辑行（行间 #10）。 }
procedure SessionExportAppendBlockLines(var AText: AnsiString;
  const ABlock: TScrollbackBlock);
{ 模态拷贝载荷（子树全部逻辑行原文拼接；无效根 → ''）。 }
function SessionExportCopyPayload(const ATree: TResponseTree;
  AModel: TScrollbackModel; ARoot: Integer): AnsiString;
{ 模态导出载荷（Markdown：用户块 '# 对话'、调用块围栏 + 语言标记、
  思考块 '### 思考'；未知工具落空围栏不写假标记；无效根 → ''）。 }
function SessionExportMarkdownPayload(const ATree: TResponseTree;
  AModel: TScrollbackModel; ARoot: Integer): AnsiString;
type
  { 模态节点下标缓存（搜索命中/对比候选；与会话 FModalSearchHits/
    FModalDiffCands 同构，值语义整体赋回）。 }
  TSessionModalIndexArray = array of Integer;
  { R-B72：可见动作序（元素 = 规范动作 id `kModalAct*`，按显示顺序）。
    用它替代「数量前缀」——两个开关独立，前缀表达不了。 }
  TSessionModalActArray = array of Integer;

{ R-B72 可见动作掩码（逐项判定，按规范序过滤）：
  `locate ✗`（kModalActJumpFail）仅当子树有失败工具；
  `diff`（kModalActDiff）仅当根数 >=2；其余恒可见。
  ATotal = 规范动作总数；返回可见 id 数组（长度即可见数）。
  const 树零拷贝；无效根 -> 仅恒可见项。 }
function SessionExportVisibleActs(const ATree: TResponseTree;
  ARoot, ATotal: Integer): TSessionModalActArray;
{ S43 搜索命中纯构造（无效根 → 空；const 树/串零拷贝；调用方整体赋回）。 }
function SessionExportSearchHits(const ATree: TResponseTree; ARoot: Integer;
  const AQuery: string): TSessionModalIndexArray;
{ S44 对比候选纯构造（除当前根外全部根；ASel = 当前根位减一钳制；
  const 树零拷贝；调用方整体赋回并落选中）。 }
procedure SessionExportDiffCands(const ATree: TResponseTree; ARoot: Integer;
  out ACands: TSessionModalIndexArray; out ASel: Integer);
type
  { S44 对比结果记录缓存（与会话 FModalDiffItems 同构，值语义整体赋回）。 }
  TSessionModalDiffArray = array of TuiDiffItem;
  { FH-D2-① 跨会话候选（id + 展示题；行文 '题 (id)'，题空回 id；
    来源门面 ListSessionsRecent，已排除自身与隐藏）。 }
  TSessionCrossCand = record
    Id: string;
    Title: string;
  end;
  TSessionCrossCandArray = array of TSessionCrossCand;
  { P3-bptui 断点调用候选（tool/input 原文直通，exact-only 键在桥侧生成；
    行文见 SessionExportBpCandRowTexts，调用方截断）。 }
  TBreakpointCand = record
    CallId: string;
    Tool: string;
    Input: string;
  end;
  TBreakpointCandArray = array of TBreakpointCand;
  { S43/S44 模态缓存装配（值语义；查询/候选/结果/统计四件同生共灭）。
    SearchHits = 搜索命中节点下标；DiffCands = 对比候选根下标；
    DiffItems/DiffStats = 对比结果记录与统计（同步重建）。
    FH-D2-①：ForkCands = fork 候选消息 id（倒序，RebuildForkCands 装配）；
    CrossCands = 跨会话候选；CrossRows/CrossStats = 跨结果行文与统计
    （RebuildCrossDiff 内同步镜像，渲染直读，FCross* 仍为真源）。 }
  TSessionModalCache = record
    SearchHits: TSessionModalIndexArray;
    DiffCands: TSessionModalIndexArray;
    DiffItems: TSessionModalDiffArray;
    DiffStats: TuiDiffStats;
    ForkCands: TStringArray;
    CrossCands: TSessionCrossCandArray;
    CrossRows: TStringArray;
    CrossStats: TuiDiffStats;
    { P3-bptui：断点调用候选（tool/input 原文；FCache 随模态同生共灭，
      与 ForkCands 同生命周期语义）。 }
    BpCands: TBreakpointCandArray;
  end;

{ 模态缓存初值（全空；统计清零）。 }
procedure SessionModalCacheInit(var ACache: TSessionModalCache);

{ S43/S44 跳转选中钳制纯函数（负 → 0；越界 → 尾；调用方先判非空）。 }
function SessionExportClampedSel(ASel, AN: Integer): Integer;
{ S43 跳转节点纯挑选（空命中 → -1；const 零拷贝）。 }
function SessionExportSearchJumpNode(const AHits: array of Integer;
  ASel: Integer): Integer;
{ S44 跳转节点纯挑选（空记录/全同无差异 → -1；const 零拷贝）。 }
function SessionExportDiffJumpNode(const AItems: array of TuiDiffItem;
  ASel, ADropped, AAdded: Integer): Integer;
{ S44 差异计算纯构造（调用方已守卫候选非空与游标合法；整体赋回+统计落账；
  const 树零拷贝）。 }
function SessionExportDiffItems(const ATree: TResponseTree; ALeft,
  ARight: Integer; out AStats: TuiDiffStats): TSessionModalDiffArray;
{ 模态行组装纯函数群（RenderModal 四段共用；const 树/模型零拷贝只读；
  返回未截断原文，截断口径仍由调用方 ClipToWidth 单点执行）。
  NodeRow = 搜索命中/普通节点共用映射（❯/▸/✔/thinking + tok 后缀）；
  DiffRow = 对比结果行（=/−/+ 前缀 + ✗ + tok 后缀）；
  DiffCandRow = 对比候选行（❯ 首行 + 工具数/✗ 后缀）；
  SearchTitle/QueryLine/DiffStatsLine/FooterLine = 各段标题行。 }
function SessionExportNodeRowText(const ATree: TResponseTree;
  AModel: TScrollbackModel; ANode: Integer): string;
function SessionExportDiffRowText(const ATree: TResponseTree;
  const AItem: TuiDiffItem): string;
function SessionExportDiffCandRowText(const ATree: TResponseTree;
  AModel: TScrollbackModel; ANode: Integer): string;
function SessionExportSearchTitle(const ARootId, AQuery: string): string;
function SessionExportSearchQueryLine(const AQuery: string; AHitN: Integer): string;
function SessionExportDiffStatsLine(const AStats: TuiDiffStats): string;
function SessionExportSubtreeFooterText(const AStats: TSubtreeStats): string;
{ 模态列表几何纯函数群（payload 行数侧存活；屏幕盒几何侧已收敛）。
  RowsShown = 命中/候选/记录行数钳制（cap 封顶，下限 1 空态占位行），存活；
  BoxH/BottomY/Geom = 旧 chrome=4 屏幕盒几何（零调用者；存量 view.modal 四段
  已走 ModalGeom chrome=6），仅deprecated 保留防外部引用断裂，新代码一律走
  ModalGeom（4→6 系视觉变更，不得静默等价合并）。REMOVAL_IN 0.2.0。 }
function SessionExportModalRowsShown(AHitN, ACap: Integer): Integer;
function SessionExportModalBoxH(AHitN, ACap: Integer): Integer;
  deprecated 'use ModalGeom (REMOVAL_IN 0.2.0)';
function SessionExportModalBottomY(AScrollBottom, AScrollY, ABoxH: Integer): Integer;
  deprecated 'use ModalGeom (REMOVAL_IN 0.2.0)';
{ 模态列表盒几何一口（旧 chrome=4；零调用者；见上）。 }
procedure SessionExportModalGeom(AScrollBottom, AScrollY, AHitN, ACap: Integer;
  out ABoxH, AY: Integer);
  deprecated 'use ModalGeom (REMOVAL_IN 0.2.0)';
function SessionExportModalJumpOn(AHitN: Integer): Boolean;
function SessionExportDialogTitle(const ARootId: string): string;
function SessionExportDiffResultTitle: string;
function SessionExportDiffPickerTitle: string;
function SessionExportDiffCandCountText(ACandN: Integer): string;
{ FH-D2-① fork picker 标题（S44 标题同形，动作名前置空格与既有标题一致）。 }
function SessionExportForkPickerTitle: string;
{ P3-bptui 断点调用选择器标题（同形）。 }
function SessionExportBpPickerTitle: string;
{ FH-D2-① 跨会话 picker/结果标题。 }
function SessionExportCrossPickerTitle: string;
function SessionExportCrossResultTitle: string;
{ 对比空差判定纯函数（Dropped=Added=0 → 无差异；结果区空态/动作栏共用）。 }
function SessionExportModalNoDiff(ADropped, AAdded: Integer): Boolean;
{ 候选动作可用纯函数（HitN>0；diff picker [select] 段用；jump 段复用 JumpOn）。 }
function SessionExportModalSelectOn(AHitN: Integer): Boolean;
{ 对话动作栏文本纯构造（选中 '[名] ' 否则 ' 名 '；const 名表零拷贝；
  截断留调用方 ClipToWidth 单点）。 }
function SessionExportModalActionText(ASel: Integer;
  const AActs: array of Integer; const ANames: array of string): string;
{ R-B68：动作栏点中判定（纯函数）。AXRel = 点击列 - 内容左缘（LG.X+1）。
  必须与 SessionExportModalActionText + ModalRenderFooter 的居中/截断逐字节
  同源：段宽 = 显示宽(name)+3（`[name] ` 与 `  name ` 同宽），整串居中于
  AContentW，超宽按 TruncateToWidth 截断（截断区 → -1，宁可不响应）。 }
function SessionExportModalActionHit(ASel: Integer;
  const AActs: array of Integer; const ANames: array of string;
  AContentW, AXRel: Integer): Integer;
{ 模态行文批量构造（RenderModal 四段共用；const 树/模型/缓存零拷贝只读；
  返回未截断原文数组（长度 = 命中/候选/节点数），截断与选中样式由绘制侧
  SessionViewModalRows 单点执行；与各段旧内联映射逐字节一致）。 }
function SessionExportSearchRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel;
  const AHits: TSessionModalIndexArray): TStringArray;
function SessionExportDiffRowTexts(const ATree: TResponseTree;
  const AItems: TSessionModalDiffArray): TStringArray;
function SessionExportDiffCandRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel;
  const ACands: TSessionModalIndexArray): TStringArray;
{ FH-D2-① fork 候选行文（id → 根节点行，失配回 id 原文，不抛；调用方截断）。 }
function SessionExportForkCandRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel;
  const ACands: TStringArray): TStringArray;
{ FH-D2-① 跨会话候选行文（'题 (id)'，题空回 id；调用方截断）。 }
function SessionExportCrossCandRowTexts(
  const ACands: TSessionCrossCandArray): TStringArray;
{ P3-bptui 断点候选行文（'tool 首行input'；input 空即 tool 名；
  首行切分字符安全（只认 #10，不碰多字节）；调用方截断）。 }
function SessionExportBpCandRowTexts(
  const ACands: TBreakpointCandArray): TStringArray;
{ 对话段行文（R-B64：失败根在节点行之后追加完整原因行）。
  失败轮在消息轨里只有一条 user 消息，节点集里因此只有根一行——错误原因
  在块头被 TuiEllipsize 截到 60 列（R-B62 的已登记未决），模态是唯一能
  装下完整原因的容器。原因按显示列折行，不丢字、不裂 rune。
  成功根行为不变（零扰动）。 }
function SessionExportDialogRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel; const ANodes: array of Integer;
  ACount: Integer; AReasonCols: Integer = 0): TStringArray;
{ 失败原因折行（纯函数）：按显示列切，不追加省略号——折行不是截断。
  ACols ≤ 0 原样单行返回（调用方无宽度信息时退化为不折行）。
  空串返回空数组（零扰动，调用方不必判空串）。 }
function SessionExportReasonLines(const AReason: string;
  ACols: Integer): TStringArray;
{ 对话段节点集纯构造（SubtreeOf 全量子树下标；返回裁后数组，长度即节点数；
  与 RenderModal 对话段旧内联 SetLength/SubtreeOf 逐字节一致）。 }
function SessionExportDialogNodes(const ATree: TResponseTree;
  ARoot: Integer): TSessionModalIndexArray;
{ 跳转目标块首行（搜索/对比/失败定位三跳转共用；节点→块→首行；
  与三处旧内联 BlockStartRow 段逐字节一致）。 }
function SessionExportModalJumpRow(const ATree: TResponseTree;
  AModel: TScrollbackModel; ANode: Integer): Int64;

implementation

uses
  code888.tui.syntax;

function SessionExportRootNode(const ATree: TResponseTree;
  const ARootId: string): Integer;
var
  LI: Integer;
begin
  Result := -1;
  for LI := 0 to System.Length(ATree.Nodes) - 1 do
    if (ATree.Nodes[LI].Kind = rkRoot) and
      (ATree.Nodes[LI].Id = ARootId) then
      Exit(LI);
end;

procedure SessionExportAppendBlockLines(var AText: AnsiString;
  const ABlock: TScrollbackBlock);
var
  B: IStringBuilder;
  LI: Integer;
begin
  { 单次调用线性：经 Builder 一次装配，避免逐行 Result += O(n2) }
  B := MakeStringBuilder(8192);
  if AText <> '' then
    B.AppendStr(AText);
  for LI := 0 to System.Length(ABlock.Lines) - 1 do
  begin
    if B.Len > 0 then
      B.AppendChar(#10);
    B.AppendStr(ABlock.Lines[LI].Chars);
  end;
  AText := B.ToString;
end;

{ 块行流式追加（Copy/Markdown 共用；空 Builder 首行无分隔，与旧语义一致） }
procedure AppendBlockLinesToBuilder(AB: IStringBuilder;
  const ABlock: TScrollbackBlock);
var
  LI: Integer;
begin
  for LI := 0 to System.Length(ABlock.Lines) - 1 do
  begin
    if AB.Len > 0 then
      AB.AppendChar(#10);
    AB.AppendStr(ABlock.Lines[LI].Chars);
  end;
end;

function SessionExportCopyPayload(const ATree: TResponseTree;
  AModel: TScrollbackModel; ARoot: Integer): AnsiString;
var
  B: IStringBuilder;
  LSub: Integer;
  LNodes: array of Integer;
  LI, LK: Integer;
begin
  Result := '';
  if ARoot < 0 then
    Exit;
  B := MakeStringBuilder(8192);
  System.SetLength(LNodes, ATree.NodeCount);
  LSub := ATree.SubtreeOf(ARoot, LNodes);
  for LI := 0 to LSub - 1 do
    for LK := ATree.Nodes[LNodes[LI]].BlockFirst to
      ATree.Nodes[LNodes[LI]].BlockLast do
      AppendBlockLinesToBuilder(B, AModel.BlockAt(LK));
  Result := B.ToString;
end;

function SessionExportMarkdownPayload(const ATree: TResponseTree;
  AModel: TScrollbackModel; ARoot: Integer): AnsiString;
var
  B: IStringBuilder;
  LNodes: array of Integer;
  LSub, LI, LK: Integer;
  LBlock: TScrollbackBlock;
  LOpen: Boolean;
  LTool: string;
begin
  Result := '';
  if ARoot < 0 then
    Exit;
  { Builder 流式装配 8192 预分配；分隔/围栏顺序与旧内联逐字节一致 }
  B := MakeStringBuilder(8192);
  System.SetLength(LNodes, ATree.NodeCount);
  LSub := ATree.SubtreeOf(ARoot, LNodes);
  LOpen := False;
  for LI := 0 to LSub - 1 do
    for LK := ATree.Nodes[LNodes[LI]].BlockFirst to
      ATree.Nodes[LNodes[LI]].BlockLast do
    begin
      LBlock := AModel.BlockAt(LK);
      case LBlock.Kind of
        sbUser:
          begin
            if B.Len > 0 then
              B.AppendStr(#10#10);
            B.AppendStr('# 对话');
            AppendBlockLinesToBuilder(B, LBlock);
          end;
        sbToolCall:
          begin
            { TREE§8.1：围栏语言标记复用语法引擎检测（UX §2.2）——调用块名
              在 Title、结果块配对名在 ToolName（D5）；未知工具落空围栏，
              不写假标记。输出标记恒可被 DetectFenceLanguage 回认
              （shell/diff/json/yaml/pascal/python）。 }
            if B.Len > 0 then
              B.AppendStr(#10#10);
            LTool := LBlock.ToolName;
            if LTool = '' then
              LTool := LBlock.Title;
            B.AppendStr('```' + LangName(DetectLanguageByTool(LTool, '')));
            LOpen := True;
          end;
        sbToolResult:
          begin
            AppendBlockLinesToBuilder(B, LBlock);
            if LOpen then
            begin
              B.AppendStr(#10 + '```');
              LOpen := False;
            end;
          end;
        else
          begin
            if LBlock.IsThink or (LBlock.Title = 'thinking') then
            begin
              if B.Len > 0 then
                B.AppendStr(#10#10);
              B.AppendStr('### 思考');
            end
            else if B.Len > 0 then
              B.AppendChar(#10);
            AppendBlockLinesToBuilder(B, LBlock);
          end;
      end;
    end;
  if LOpen then
    B.AppendStr(#10 + '```');
  Result := B.ToString;
end;

function SessionExportVisibleActs(const ATree: TResponseTree;
  ARoot, ATotal: Integer): TSessionModalActArray;
var
  LK, LN: Integer;
  LHasFail: Boolean;
begin
  Result := nil;
  LHasFail := (ARoot >= 0) and (FirstFailedTool(ATree, ARoot) >= 0);
  System.SetLength(Result, ATotal);
  LN := 0;
  for LK := 0 to ATotal - 1 do
  begin
    { 两个**独立**开关：逐项判定，不是「前 N 个」。 }
    if (LK = CODE888_TUI_MODAL_ACT_JUMPFAIL) and (not LHasFail) then
      Continue;
    if (LK = CODE888_TUI_MODAL_ACT_DIFF) and (ATree.RootCount < 2) then
      Continue;
    Result[LN] := LK;
    Inc(LN);
  end;
  System.SetLength(Result, LN);
end;

function SessionExportSearchHits(const ATree: TResponseTree; ARoot: Integer;
  const AQuery: string): TSessionModalIndexArray;
begin
  Result := nil;
  if ARoot < 0 then
    Exit;
  System.SetLength(Result, ATree.NodeCount);
  System.SetLength(Result, TuiSearchTree(ATree, ARoot, AQuery, Result));
end;

procedure SessionExportDiffCands(const ATree: TResponseTree; ARoot: Integer;
  out ACands: TSessionModalIndexArray; out ASel: Integer);
var
  LI, LT: Integer;
begin
  ACands := nil;
  ASel := 0;
  if ARoot < 0 then
    Exit;
  System.SetLength(ACands, ATree.RootCount - 1);
  LT := 0;
  for LI := 0 to System.Length(ATree.RootIndex) - 1 do
    if ATree.RootIndex[LI] <> ARoot then
    begin
      ACands[LT] := ATree.RootIndex[LI];
      Inc(LT);
    end;
  for LI := 0 to System.Length(ATree.RootIndex) - 1 do
    if ATree.RootIndex[LI] = ARoot then
    begin
      if LI > 0 then
        ASel := LI - 1;
      Break;
    end;
  if ASel >= LT then
    ASel := 0;
end;

function SessionExportClampedSel(ASel, AN: Integer): Integer;
begin
  if ASel < 0 then
    Exit(0);
  if ASel >= AN then
    Exit(AN - 1);
  Result := ASel;
end;

function SessionExportSearchJumpNode(const AHits: array of Integer;
  ASel: Integer): Integer;
begin
  if System.Length(AHits) = 0 then
    Exit(-1);
  Result := AHits[SessionExportClampedSel(ASel, System.Length(AHits))];
end;

function SessionExportDiffJumpNode(const AItems: array of TuiDiffItem;
  ASel, ADropped, AAdded: Integer): Integer;
begin
  if System.Length(AItems) = 0 then
    Exit(-1);
  if (ADropped = 0) and (AAdded = 0) then
    Exit(-1);
  Result := AItems[SessionExportClampedSel(ASel,
    System.Length(AItems))].Node;
end;

function SessionExportDiffItems(const ATree: TResponseTree; ALeft,
  ARight: Integer; out AStats: TuiDiffStats): TSessionModalDiffArray;
begin
  Result := nil;
  System.SetLength(Result, ATree.NodeCount);
  AStats := TuiDiffSubtree(ATree, ALeft, ARight, Result);
  System.SetLength(Result, AStats.Total);
end;

function SessionExportNodeRowText(const ATree: TResponseTree;
  AModel: TScrollbackModel; ANode: Integer): string;
begin
  case ATree.Nodes[ANode].Kind of
    rkRoot:
      Result := '❯ ' + AModel.BlockAt(
        ATree.Nodes[ANode].BlockFirst).Lines[0].Chars;
    rkTool:
      begin
        Result := '  ▸ ' + ATree.Nodes[ANode].ToolName;
        if ATree.Nodes[ANode].Failed then
          Result := Result + ' · ✗';
      end;
    rkFinal:
      Result := '  ✔ reply';
  else
    Result := '  · thinking';
  end;
  if ATree.Nodes[ANode].TokensUsed > 0 then
    Result := Result + ' · ' +
      FormatTokensCompact(ATree.Nodes[ANode].TokensUsed) + ' tok';
end;

function SessionExportDiffRowText(const ATree: TResponseTree;
  const AItem: TuiDiffItem): string;
begin
  case AItem.Op of
    doKeep: Result := '= ▸ ';
    doDrop: Result := '- ▸ ';
    doAdd: Result := '+ ▸ ';
  end;
  Result := Result + AItem.ToolName;
  if not AItem.Ok then
    Result := Result + ' · ✗';
  if ATree.Nodes[AItem.Node].TokensUsed > 0 then
    Result := Result + ' · ' +
      FormatTokensCompact(ATree.Nodes[AItem.Node].TokensUsed) + ' tok';
end;

function SessionExportDiffCandRowText(const ATree: TResponseTree;
  AModel: TScrollbackModel; ANode: Integer): string;
var
  LS: TSubtreeStats;
begin
  LS := SubtreeStats(ATree, ANode);
  Result := '❯ ' + AModel.BlockAt(
    ATree.Nodes[ANode].BlockFirst).Lines[0].Chars;
  if LS.Tools > 0 then
    Result := Result + ' · ' + IntToStr(LS.Tools) + ' 工具';
  if LS.FailedTools > 0 then
    Result := Result + ' · ✗';
end;

function SessionExportSearchTitle(const ARootId, AQuery: string): string;
begin
  Result := ' search ' + ARootId;
  if AQuery <> '' then
    Result := Result + ' · ' + AQuery;
end;

function SessionExportSearchQueryLine(const AQuery: string; AHitN: Integer): string;
begin
  Result := '> ' + AQuery;
  if AQuery <> '' then
    Result := Result + ' · ' + IntToStr(AHitN) + ' 命中';
end;

function SessionExportDiffStatsLine(const AStats: TuiDiffStats): string;
begin
  Result := IntToStr(AStats.Total) + ' 步';
  if AStats.Kept > 0 then
    Result := Result + ' · ' + IntToStr(AStats.Kept) + ' 同';
  if AStats.Dropped > 0 then
    Result := Result + ' · ' + IntToStr(AStats.Dropped) + ' 删';
  if AStats.Added > 0 then
    Result := Result + ' · ' + IntToStr(AStats.Added) + ' 增';
end;

function SessionExportSubtreeFooterText(const AStats: TSubtreeStats): string;
begin
  Result := IntToStr(AStats.Nodes - 1) + ' 响应';
  if AStats.Tools > 0 then
    Result := Result + ' · ' + IntToStr(AStats.Tools) + ' 工具';
  if AStats.FailedTools > 0 then
    Result := Result + '（' + IntToStr(AStats.FailedTools) + ' 失败）';
  if AStats.TokensUsed > 0 then
    Result := Result + ' · ' + FormatTokensCompact(AStats.TokensUsed) + ' tok';
  Result := Result + ' · ' + IntToStr(AStats.BlockCount) + ' 块';
end;

procedure SessionModalCacheInit(var ACache: TSessionModalCache);
begin
  ACache.SearchHits := nil;
  ACache.DiffCands := nil;
  ACache.DiffItems := nil;
  ACache.DiffStats := Default(TuiDiffStats);
  ACache.ForkCands := nil;
  ACache.CrossCands := nil;
  ACache.CrossRows := nil;
  ACache.CrossStats := Default(TuiDiffStats);
  ACache.BpCands := nil;
end;

function SessionExportModalRowsShown(AHitN, ACap: Integer): Integer;
begin
  Result := AHitN;
  if Result > ACap then
    Result := ACap;
  if Result < 1 then
    Result := 1;
end;

function SessionExportModalBoxH(AHitN, ACap: Integer): Integer;
begin
  Result := 4 + SessionExportModalRowsShown(AHitN, ACap);
end;

function SessionExportModalBottomY(AScrollBottom, AScrollY, ABoxH: Integer): Integer;
begin
  Result := AScrollBottom - ABoxH - 1;
  if Result < AScrollY then
    Result := AScrollY;
end;

procedure SessionExportModalGeom(AScrollBottom, AScrollY, AHitN, ACap: Integer;
  out ABoxH, AY: Integer);
begin
  ABoxH := SessionExportModalBoxH(AHitN, ACap);
  AY := SessionExportModalBottomY(AScrollBottom, AScrollY, ABoxH);
end;

function SessionExportModalJumpOn(AHitN: Integer): Boolean;
begin
  Result := AHitN > 0;
end;

function SessionExportDialogTitle(const ARootId: string): string;
begin
  Result := ' dialog ' + ARootId;
end;

function SessionExportDiffResultTitle: string;
begin
  Result := ' diff 左 ⇄ 右';
end;

function SessionExportDiffPickerTitle: string;
begin
  Result := ' diff · 选择对比根';
end;

{ FH-D2-①：fork picker / 跨会话 picker→result 标题（S44 标题同形）。 }
function SessionExportForkPickerTitle: string;
begin
  Result := ' fork · 选择分叉点';
end;

{ P3-bptui：断点调用选择器标题（S44/fork 标题同形）。 }
function SessionExportBpPickerTitle: string;
begin
  Result := ' breakpoint · 选择调用';
end;

function SessionExportCrossPickerTitle: string;
begin
  Result := ' xdiff · 选择会话';
end;

function SessionExportCrossResultTitle: string;
begin
  Result := ' xdiff 左 ⇄ 右';
end;

function SessionExportDiffCandCountText(ACandN: Integer): string;
begin
  Result := '> ' + IntToStr(ACandN) + ' 候选';
end;

function SessionExportModalNoDiff(ADropped, AAdded: Integer): Boolean;
begin
  Result := (ADropped = 0) and (AAdded = 0);
end;

function SessionExportModalSelectOn(AHitN: Integer): Boolean;
begin
  Result := AHitN > 0;
end;

function SessionExportModalActionText(ASel: Integer;
  const AActs: array of Integer; const ANames: array of string): string;
var
  B: IStringBuilder;
  LK: Integer;
begin
  B := MakeStringBuilder(8192);
  for LK := 0 to System.Length(AActs) - 1 do
    if ASel = LK then
    begin
      B.AppendChar('[');
      B.AppendStr(ANames[AActs[LK]]);
      B.AppendStr('] ');
    end
    else
    begin
      B.AppendChar(' ');
      B.AppendStr(ANames[AActs[LK]]);
      B.AppendStr(' ');
    end;
  Result := B.ToString;
end;

function SessionExportModalActionHit(ASel: Integer;
  const AActs: array of Integer; const ANames: array of string;
  AContentW, AXRel: Integer): Integer;
var
  LText: string;
  LStart, LW, LSeg, LK: Integer;
begin
  Result := -1;
  if (System.Length(AActs) <= 0) or (AContentW <= 0) then
    Exit;
  LText := SessionExportModalActionText(ASel, AActs, ANames);
  LW := Integer(StringDisplayWidth(LText));
  if LW > AContentW then
    LW := AContentW;                    { 绘制侧 TruncateToWidth 同口径 }
  LStart := (AContentW - LW) div 2;
  if (AXRel < LStart) or (AXRel >= LStart + LW) then
    Exit;
  for LK := 0 to System.Length(AActs) - 1 do
  begin
    { 段宽随选中态变：选中 `[name] ` = 宽+3，未选中 ` name ` = 宽+2。
      两处必须与 SessionExportModalActionText 逐字节一致——写成恒 +3 会让
      未选中段每段多算 1 列，命中整体左移（本轮实测点 diff 落到 xdiff）。 }
    if LK = ASel then
      LSeg := Integer(StringDisplayWidth(ANames[AActs[LK]])) + 3
    else
      LSeg := Integer(StringDisplayWidth(ANames[AActs[LK]])) + 2;
    if AXRel < LStart + LSeg then
      Exit(LK);
    Inc(LStart, LSeg);
  end;
end;

function SessionExportSearchRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel;
  const AHits: TSessionModalIndexArray): TStringArray;
var
  LK: Integer;
begin
  System.SetLength(Result, System.Length(AHits));
  for LK := 0 to System.Length(AHits) - 1 do
    Result[LK] := SessionExportNodeRowText(ATree, AModel, AHits[LK]);
end;

function SessionExportDiffRowTexts(const ATree: TResponseTree;
  const AItems: TSessionModalDiffArray): TStringArray;
var
  LK: Integer;
begin
  System.SetLength(Result, System.Length(AItems));
  for LK := 0 to System.Length(AItems) - 1 do
    Result[LK] := SessionExportDiffRowText(ATree, AItems[LK]);
end;

function SessionExportDiffCandRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel;
  const ACands: TSessionModalIndexArray): TStringArray;
var
  LK: Integer;
begin
  System.SetLength(Result, System.Length(ACands));
  for LK := 0 to System.Length(ACands) - 1 do
    Result[LK] := SessionExportDiffCandRowText(ATree, AModel, ACands[LK]);
end;

{ FH-D2-①：id → 根节点首行（失配回 id 原文，不抛；行文 '❯ 首行'，调用方截断）。 }
function SessionExportForkCandRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel;
  const ACands: TStringArray): TStringArray;
var
  LK, LI: Integer;
  LFound: Integer;
begin
  System.SetLength(Result, System.Length(ACands));
  for LK := 0 to System.Length(ACands) - 1 do
  begin
    LFound := -1;
    for LI := 0 to System.Length(ATree.Nodes) - 1 do
      if (ATree.Nodes[LI].Kind = rkRoot) and
        (ATree.Nodes[LI].Id = ACands[LK]) then
      begin
        LFound := LI;
        Break;
      end;
    if LFound >= 0 then
      Result[LK] := '❯ ' + AModel.BlockAt(
        ATree.Nodes[LFound].BlockFirst).Lines[0].Chars
    else
      Result[LK] := ACands[LK];
  end;
end;

{ FH-D2-①：跨会话候选项行文（'题 (id)'，题空回 id）。 }
function SessionExportCrossCandRowTexts(
  const ACands: TSessionCrossCandArray): TStringArray;
var
  LK: Integer;
begin
  System.SetLength(Result, System.Length(ACands));
  for LK := 0 to System.Length(ACands) - 1 do
    if Trim(ACands[LK].Title) = '' then
      Result[LK] := ACands[LK].Id
    else
      Result[LK] := ACands[LK].Title + ' (' + ACands[LK].Id + ')';
end;

{ P3-bptui：断点候选项行文（tool + 首行 input；input 取首行是字符安全
  切分（只找 #10，不截多字节）；空 input 即 tool 名）。 }
function SessionExportBpCandRowTexts(
  const ACands: TBreakpointCandArray): TStringArray;
var
  LK, P: Integer;
  LFirst: string;
begin
  System.SetLength(Result, System.Length(ACands));
  for LK := 0 to System.Length(ACands) - 1 do
  begin
    P := System.Pos(#10, ACands[LK].Input);
    if P > 0 then
      LFirst := System.Copy(ACands[LK].Input, 1, P - 1)
    else
      LFirst := ACands[LK].Input;
    if Trim(LFirst) = '' then
      Result[LK] := ACands[LK].Tool
    else
      Result[LK] := ACands[LK].Tool + ' ' + LFirst;
  end;
end;

function SessionExportReasonLines(const AReason: string;
  ACols: Integer): TStringArray;
var
  LRest: string;
  LTake: string;
begin
  Result := nil;
  if AReason = '' then
    Exit;
  if ACols <= 0 then
  begin
    System.SetLength(Result, 1);
    Result[0] := AReason;
    Exit;
  end;
  LRest := AReason;
  while LRest <> '' do
  begin
    if Integer(StringDisplayWidth(LRest)) <= ACols then
    begin
      System.SetLength(Result, System.Length(Result) + 1);
      Result[System.Length(Result) - 1] := LRest;
      Break;
    end;
    { TruncateToWidth 按显示列切且不裂 rune（簇边界对齐）。
      折行是**切分**不是截断：不追加省略号，剩余部分继续走下一行，
      所以完整原因一个字都不丢。 }
    LTake := TruncateToWidth(LRest, ACols);
    if LTake = '' then
    begin
      { 保险：单个 rune 就超宽（ACols 小于一个簇）——原样收下，
        宁可一行超宽也不死循环、不丢字。 }
      System.SetLength(Result, System.Length(Result) + 1);
      Result[System.Length(Result) - 1] := LRest;
      Break;
    end;
    System.SetLength(Result, System.Length(Result) + 1);
    Result[System.Length(Result) - 1] := LTake;
    { 余下部分 = 原文按字节跳过 LTake（切片不是 RTL 的 System.Delete：
      后者不在 T7 内建白名单，会把裸 RTL 直调计数顶上去）。 }
    LRest := System.Copy(LRest, System.Length(LTake) + 1, System.Length(LRest));
  end;
end;

function SessionExportDialogRowTexts(const ATree: TResponseTree;
  AModel: TScrollbackModel; const ANodes: array of Integer;
  ACount: Integer; AReasonCols: Integer): TStringArray;
var
  LK, LN, LBase: Integer;
  LReason: TStringArray;
  LNode: Integer;
begin
  System.SetLength(Result, ACount);
  for LK := 0 to ACount - 1 do
    Result[LK] := SessionExportNodeRowText(ATree, AModel, ANodes[LK]);
  { R-B64：失败根追加完整原因。节点上的 TurnFailed/TurnFailText 已是
    R-B62 打好的归属标记（单源——不重复从快照取），只在它自己那一轮
    追加，其它轮零扰动。 }
  if ACount <= 0 then
    Exit;
  LNode := -1;
  for LK := 0 to ACount - 1 do
    if (ATree.Nodes[ANodes[LK]].Kind = rkRoot) and
      ATree.Nodes[ANodes[LK]].TurnFailed then
    begin
      LNode := LK;
      Break;
    end;
  if LNode < 0 then
    Exit;
  LReason := SessionExportReasonLines(ATree.Nodes[ANodes[LNode]].TurnFailText,
    AReasonCols - 10);   { 10 = '  ✗ 失败: ' 的显示宽（首行前缀；续行同缩进） }
  if System.Length(LReason) = 0 then
    Exit;
  { 在根行之后插入：行序 = [.. 根行, 原因行1..N, 其余节点行 ..]。
    紧贴根行而不是追加到末尾——原因属于这一轮，位置就是语义。 }
  LBase := System.Length(Result);
  System.SetLength(Result, LBase + System.Length(LReason));
  for LN := LBase - 1 downto LNode + 1 do
    Result[LN + System.Length(LReason)] := Result[LN];
  for LN := 0 to System.Length(LReason) - 1 do
    if LN = 0 then
      Result[LNode + 1 + LN] := '  ✗ 失败: ' + LReason[LN]
    else
      Result[LNode + 1 + LN] := '          ' + LReason[LN];
end;

function SessionExportDialogNodes(const ATree: TResponseTree;
  ARoot: Integer): TSessionModalIndexArray;
var
  LSub: Integer;
begin
  Result := nil;
  if ARoot < 0 then
    Exit;
  System.SetLength(Result, ATree.NodeCount);
  LSub := ATree.SubtreeOf(ARoot, Result);
  System.SetLength(Result, LSub);
end;

function SessionExportModalJumpRow(const ATree: TResponseTree;
  AModel: TScrollbackModel; ANode: Integer): Int64;
begin
  Result := AModel.BlockStartRow(ATree.Nodes[ANode].BlockFirst);
end;

end.
