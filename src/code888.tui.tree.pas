{ T4 三树命名冻结（见 docs/tui/view-ruling.md 三树命名节）：本单元 = 响应派生索引
  只读（TSessionResponseTree 投影/导航/tokens，不持会话）；不改名不改逻辑；
  REMOVAL_IN：无（keep 冻结）。 }
unit code888.tui.tree;

{**
 * 消息响应树（TREE.md M13·S22）。
 *
 * 一条用户消息 → 其全部响应（思考/工具调用/工具结果/子代理/最终答复）的
 * 父子归属——派生索引结构：纯函数构建，协议/块流零改动。
 *
 * 数据源：TSessionSnapshot（不可变深快照）。节点块范围由
 * scrollback.projection.MessageBlockCount 派生（分裂规则与块投影单源一致；
 * 本单元不依赖 scrollback Model/viewport/layout/mermaid 实现）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.unicode,
  nextpas.core.text.utf8,
  nextpas.core.text.width,
  code888.protocol,
  code888.session,
  code888.tui.scrollback.projection,
  code888.tui.scrollback.types,
  code888.tui.tree.nav,
  code888.shared.tokens,
  code888.shared.textfit,
  code888.version;

type
  { 折叠根 Id 集（S41：跨快照/会话恢复；与 app.FoldTree 同构） }
  TuiRootIdArray = array of string;

  { S42 子树统计：纯数据，一次单遍聚合得出；消费方=Summary 折叠摘要行 +
    RenderModal 统计脚注 }
  TSubtreeStats = record
    Nodes: Integer;        { 子树节点总数（含根；零块节点亦计入） }
    Tools: Integer;        { 子树内 rkTool 节点数 }
    FailedTools: Integer;  { 子树内 rkTool 且 Failed 节点数 }
    Finals: Integer;       { 子树内 rkFinal 节点数；预留字段——当前消费方
                              （Summary/ModalFooter）均不展示（closeout issue 3） }
    TokensUsed: Int64;     { token 总量 = Σ 节点 Budget.TokensUsed（=Input+Output，protocol L1543；非输出侧） }
    BlockCount: Integer;   { 子树内非空块数 = Σ max(0, BlockLast−BlockFirst+1)；零块节点（倒置区间）贡献 0 }
  end;

  { S44 子树对比：diff 记录与统计（TuiDiffSubtree 输出） }
  TuiDiffOp = (doKeep, doDrop, doAdd);   { 公共 / 左独有 / 右独有 }
  TuiDiffItem = record
    Op: TuiDiffOp;
    ToolName: string;
    Ok: Boolean;         { Ok = not Failed }
    Node: Integer;       { doKeep/doDrop=左侧 Nodes 下标、doAdd=右侧 Nodes 下标 }
  end;
  TuiDiffStats = record
    Total: Integer;      { 记录总数 = Kept+Dropped+Added（≤ 左n+右m） }
    LeftTools: Integer;  { 左侧子树 rkTool 数 }
    RightTools: Integer; { 右侧子树 rkTool 数 }
    Kept: Integer;
    Dropped: Integer;
    Added: Integer;
  end;

  { 节点角色 }
  TRespKind = (rkRoot, rkCommentary, rkTool, rkFinal);

  TResponseNode = record
    Id: string;                  { 消息 Id }
    Kind: TRespKind;             { 节点角色 }
    FirstLine: string;           { rkRoot：用户消息首行（摘要/模态显示） }
    SearchText: string;          { S43：搜索匹配全文——构建期 parts 拼装（part 间 #10、不截断）；隐式根留空 }
    ToolName: string;            { rkTool：工具名（call id 配对）；隐式根：『… 续』 }
    Failed: Boolean;             { 消息级失败（rkTool：工具结果 !Ok） }
    { R-B62：turn 级失败（仅 rkRoot 且是快照 ErrorAtMsgId 指向的那一轮）。
      与 Failed 分开：Failed 是「这轮里的工具失败了」，TurnFailed 是
      「这轮根本没跑完」——两者的下一步动作不同，不能混用一个位。 }
    TurnFailed: Boolean;
    TurnFailText: string;        { TurnFailed 时的原因原文（空 = 无可读原因） }
    { R-B81：turn 级**取消**（用户 Ctrl+C / /cancel）。与 TurnFailed 分开：
      取消是用户主动行为、没有「原因」可给，标记文案也不同（⊘ 已中断）。
      取消只会发生在在飞的那一轮，故构建时落在**最后一个根**。 }
    TurnCancelled: Boolean;
    TokensUsed: Int64;           { token 总量（Budget.TokensUsed=Input+Output，protocol L1543；非输出侧） }
    BlockFirst, BlockLast: Integer;  { 块流线性范围 [first,last]；零块消息 → BlockFirst=BlockLast+1（倒置区间），长度一律按 BlockLast−BlockFirst+1 计算 }
  end;

  TResponseTree = record
    Nodes: array of TResponseNode;     { 按块序排列（BlockFirst 单调；零块节点允许相等） }
    RootIndex: array of Integer;       { 根节点在 Nodes 的下标（块序） }
    function RootOf(ABlockIndex: Integer): Integer;   { 块 → 根（Nodes 下标；-1 = 无） }
    function SubtreeOf(ARoot: Integer; out V: array of Integer): Integer; { 子树节点下标集 }
    function Summary(ARoot: Integer; AMaxWidth: Integer = 0): string;  { 折叠摘要（1 行，树级折叠文本）；AMaxWidth≤0 不裁剪 }
    function NodeCount: Integer;
    function RootCount: Integer;
  end;

{ 构建（纯函数）：用户消息 → 新根；assistant final → rkFinal；
  其余 assistant → rkCommentary；mrTool → rkTool（call id 配对名字）；
  快照以响应开头（续跑加载）→ 合成隐式根 }
function TuiBuildTree(const ASnap: TSessionSnapshot): TResponseTree;

{ 子树首个失败工具节点（Nodes 下标；TREE.md §3.3 错误路径导航用；
  [ARoot, 下一根) 内第一个 Kind=rkTool 且 Failed 的节点；无 → -1） }
function FirstFailedTool(const ATree: TResponseTree; ARoot: Integer): Integer;

{ S43 子树搜索：命中节点下标集（[ARoot, 下一根)，按块序）。
  匹配面=节点 SearchText 全文 + 仅 rkTool 并入 ToolName；空查询（Trim 后）→ 0；
  大小写不敏感=UTF8ToLower（Unicode simple lowercase，ASCII 快速路径等价）后连续子串 Pos，
  零评分零排序；ARoot<0 或 ≥NodeCount → 0——ARoot=-1 为全局语义的文档占位，本切片恒 0 命中
  （禁止复用为全树扫描，未来全局搜索须走新独立入口）；V 容量不足写保护截断，返回命中总数 }
function TuiSearchTree(const ATree: TResponseTree; ARoot: Integer;
  const AQuery: string; out V: array of Integer): Integer;

{ S44 子树对比：两棵子树 rkTool 序列 (ToolName, Ok) 的 diff。
  对比面=仅 [ARoot,下一根) 内 rkTool 节点（ToolName 精确相等 且 Ok 相等，
  无大小写折叠/Trim——与 S43 查询面 UTF8ToLower 刻意区分：对比=结构语义、
  搜索=文本语义）；SearchText/FirstLine/块区间/正文不参与；隐式根自身不产生
  记录（其 rkTool 照常参与）。
  算法=公共前后缀剥离 + 中缀 LCS DP（Int32 全表 O(nm)，n·m 以 Int64 计）；
  中缀 n·m>1_000_000（≈4MB）→ 降级『左删+右增』零虚假 =（近似；阈值与
  session.export.SessionDiffStrings 同值同语义，互链见 session CONTRACT
  FH-F：域不同故各一实现，不合并不改值）；
  输出左序（doKeep/doDrop 的 Node=左侧 Nodes 下标、doAdd=右侧）；
  记录数≤左n+右m；ALeft/ARight 任一 <0 或 ≥NodeCount → Default 全零且 V 零写入；
  V 容量不足写保护截断、返回总数 }
function TuiDiffSubtree(const ATree: TResponseTree; ALeft, ARight: Integer;
  out V: array of TuiDiffItem): TuiDiffStats;

{ F-series Wave 4c: 本树首行序列（各节点 SearchText 首行，空跳过；
  跨会话文本 diff 的本侧输入，调用方 nodemodal 装配）+ 跨会话文本 diff 纯面
  （会话 A 文本序列 vs 会话 B 文本序列；精确相等 LCS 双面，与 TuiDiffSubtree
  结构面正交；域内纯函数，调用方传两文本数组，Node 恒 -1）。 }
function TreeNodeFirstLines(const ATree: TResponseTree): TStringArray;
function TuiDiffSessionsText(const ATextsA, ATextsB: array of string;
  out V: array of TuiDiffItem): TuiDiffStats;

{ S41 折叠恢复辅助：按树过滤折叠根 Id 集（保序去重、剔陈旧/空串；
  隐式根同为 rkRoot 参与匹配） }
function FilterExistingRootIds(const ATree: TResponseTree;
  const AIds: array of string): TuiRootIdArray;

{ S42：单遍聚合子树统计；[ARoot, 下一根)；ARoot<0 或 ≥NodeCount → Default（全零） }
function SubtreeStats(const ATree: TResponseTree; ARoot: Integer): TSubtreeStats;

{ S42：token 紧凑展示（对齐 codex helpers.rs：≥1000 就近舍入（0.5 进位，half-up）、
  分级 K/M/B/T、后缀大写；999999 → '1000K' 属预期进位；负值钳 0）。
  G15：双跳收敛后唯一薄包装（直调 shared.tokens 单源，中间层 tree.tokens 已删；
  本包装 deprecated 一轮，新代码直调 shared，REMOVAL_IN 0.2.0 删除，
  见 docs/tui/forwarding-ruling.md G15-1） }
function FormatTokensCompact(const AValue: Int64): string;
  deprecated 'use code888.shared.tokens.FormatTokensCompact (REMOVAL_IN 0.2.0)';

{ D3 全局圈导航纯逻辑单源见 code888.tui.tree.nav（本单元仅复用别名） }
const
  kNavMaxTicks = code888.tui.tree.nav.kNavMaxTicks;
  kNavRadiusX = code888.tui.tree.nav.kNavRadiusX;
  kNavRadiusY = code888.tui.tree.nav.kNavRadiusY;
  kNavWidth = code888.tui.tree.nav.kNavWidth;
  kNavHeight = code888.tui.tree.nav.kNavHeight;
  { R-B63：用户首行的显示列上限（原实现用 40 **字节**，纯中文只装 13 个字
    = 26 列，白丢 14 列；System.Copy 按字节切还会切出半个汉字）。 }
  kFirstLineCols = 40;

type
  TNavTick = code888.tui.tree.nav.TNavTick;
  TNavTickArray = code888.tui.tree.nav.TNavTickArray;

function BuildNavTicks(ARootCount: Integer;
  const AStates: array of TReqSpanState): TNavTickArray;
function NavTickCell(ATick, ACount: Integer; out ADX, ADY: Integer): Boolean;
function NavTickAt(ADX, ADY, ACount: Integer): Integer;

implementation

{ S42：单遍聚合子树统计（替代 SubtreeOf+LSubtreeTokenSum+LSubtreeFailed 三遍）——
  N 含根；BlockCount=span 求和（倒置区间 BlockLast<BlockFirst 得 0，零块节点不计）；
  禁止 FPC RTL Math.Max，用显式 if }
function SubtreeStats(const ATree: TResponseTree; ARoot: Integer): TSubtreeStats;
var
  LI, LEnd, LSpan: Integer;
begin
  Result := Default(TSubtreeStats);
  if (ARoot < 0) or (ARoot >= System.Length(ATree.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ARoot to LEnd - 1 do
  begin
    Inc(Result.Nodes);
    case ATree.Nodes[LI].Kind of
      rkTool:
        begin
          Inc(Result.Tools);
          if ATree.Nodes[LI].Failed then
            Inc(Result.FailedTools);
        end;
      rkFinal:
        Inc(Result.Finals);
      else
        ;
    end;
    Inc(Result.TokensUsed, ATree.Nodes[LI].TokensUsed);
    LSpan := ATree.Nodes[LI].BlockLast - ATree.Nodes[LI].BlockFirst + 1;
    if LSpan > 0 then
      Inc(Result.BlockCount, LSpan);
  end;
end;

{ N4/G15：保留调用面包装（体内仅一行委托 shared.tokens 单源直调，禁自算阈值，
  禁经 tree.tokens 中转（中间层已删）；见 check-duplication 规则 3/3b；
  S42 口径见 shared.tokens；deprecated 一轮，REMOVAL_IN 0.2.0）。 }
function FormatTokensCompact(const AValue: Int64): string;
begin
  Result := code888.shared.tokens.FormatTokensCompact(AValue);
end;

{ D3 单源见 code888.tui.tree.nav（本包装保持既有调用面） }
function BuildNavTicks(ARootCount: Integer;
  const AStates: array of TReqSpanState): TNavTickArray;
begin
  Result := code888.tui.tree.nav.BuildNavTicks(ARootCount, AStates);
end;

function NavTickCell(ATick, ACount: Integer; out ADX, ADY: Integer): Boolean;
begin
  Result := code888.tui.tree.nav.NavTickCell(ATick, ACount, ADX, ADY);
end;

function NavTickAt(ADX, ADY, ACount: Integer): Integer;
begin
  Result := code888.tui.tree.nav.NavTickAt(ADX, ADY, ACount);
end;

{ 折叠摘要（1 行）：❯ <用户首行> · N 响应 · K 工具 · F✗ · M tok（Enter 展开）。
  S42：单遍 SubtreeStats 收敛三遍扫描；N=Nodes−1（子树响应数，不含根）；
  AMaxWidth≤0 不裁剪；超宽先截首行段保统计段与尾缀（裁决 R1/R2，不追加省略号） }
function TResponseTree.Summary(ARoot: Integer; AMaxWidth: Integer): string;
const
  kHint = '（Enter 展开）';
  { R-B81：取消标记段（与失败原因同位置：tail 段之前、可读）。 }
  kCancelSeg = ' · ⊘ 已中断';
  { R-B6/R-B15：子树有失败工具时，折叠组头常驻「下一步动作」。
    真 tmux 复现（R-B5）：失败块在折叠组内/被 reasoning 冲走，真人只看到
    ✗ 计数却不知怎么解。**组头只持 Failed 布尔、无错误文本**，无法按原因
    分类（R-B15 真 tmux：full-access 已设仍被 chain 拒，旧写死「授权
    旧「/profile」死路，R-B18 已改 config+restart）。故组头只给「展开看原因」——展开后工具块/状态栏
    按错误分类给可照做动作（scrollback.types.TuiToolFailureActionOf 单源）。 }
  kTreeFailAction = ' · action: 展开(Enter)看原因';
  { R-B62：turn 级失败原因在组头的显示上限。够看出「连接失败 / 鉴权失败 /
    模型名错」这一层分类，又不至于把首行挤没（首行 40 字已是硬上限）。 }
  kTurnFailWidth = 60;
var
  LMsg, LSegs, LFull, LS: string;
  LStats: TSubtreeStats;
  LLimit: Integer;
begin
  if (ARoot < 0) or (ARoot >= System.Length(Nodes)) then
    Exit('');
  LMsg := '';
  if Nodes[ARoot].Kind = rkRoot then
    LMsg := Nodes[ARoot].FirstLine;
  if LMsg = '' then
  begin
    LMsg := Nodes[ARoot].Id;
    if Nodes[ARoot].ToolName <> '' then
      LMsg := Nodes[ARoot].ToolName;   { 隐式根：显示「… 续」 }
  end;
  if LMsg = '' then
    LMsg := '…';
  { R-B63：40 上限按**显示列**（原 UTF8SafeTruncate(…, 40) 按字节：纯中文
    只有 13 个字 = 26 列）。FirstLine 在构建期已按列截断，此处是兜底
    （隐式根 Id 等其它来源可能更长），幂等——已不超宽的串原样返回。 }
  if Integer(StringDisplayWidth(LMsg)) > kFirstLineCols then
    LMsg := TuiEllipsize(LMsg, kFirstLineCols);
  LStats := SubtreeStats(Self, ARoot);
  LS := '';
  if LStats.Nodes > 1 then
    LS := LS + ' · ' + IntToStr(LStats.Nodes - 1) + ' 响应';
  if LStats.Tools > 0 then
    LS := LS + ' · ' + IntToStr(LStats.Tools) + ' 工具';
  if LStats.FailedTools > 0 then
    LS := LS + ' · ' + IntToStr(LStats.FailedTools) + '✗' + kTreeFailAction;
  { R-B62：turn 级失败（这轮根本没跑完）——与工具失败并列但语义不同，
    给的是原因而不是「展开看原因」（展开也没有更多内容，糊弄比不给更糟）。
    ★ 位置必须在 tail 段之前，且 kTreeFailAction 不叠加——实测旧屏里失败轮
    只剩一条裸用户消息 + 「（Enter 展开）」这种点了没反应的提示。 }
  if Nodes[ARoot].TurnFailed then
  begin
    LS := LS + ' · ✗ 失败: ' + TuiEllipsize(Nodes[ARoot].TurnFailText, kTurnFailWidth);
  end;
  { R-B81：取消标记。与失败同级位置（tail 段之前）；取消轮同样没有可展开
    内容，尾缀一并抑制——理由与 R-B62c 相同（死路提示比不给更糟）。 }
  if Nodes[ARoot].TurnCancelled then
    LS := LS + kCancelSeg;
  if LStats.TokensUsed > 0 then
    LS := LS + ' · ' + FormatTokensCompact(LStats.TokensUsed) + ' tok';
  LFull := '❯ ' + LMsg + LS + kHint;
  { R-B62c：turn 级失败的根**没有可展开内容**（失败轮只落了 user 消息，
    其后无 assistant/tool）。此时「（Enter 展开）」是死路提示——按下去
    什么都没有，比不给提示更糟。改为审核定：失败根不挂展开尾缀。 }
  if Nodes[ARoot].TurnFailed or Nodes[ARoot].TurnCancelled then
    LFull := '❯ ' + LMsg + LS;
  if (AMaxWidth > 0) and
    (Integer(StringDisplayWidth(LFull)) > AMaxWidth) then
  begin
    { R-B62b：**全按显示列算**。旧实现用 System.Length（字节）算预算：
      12 个汉字 = 24 列但 36 字节，中文首行被腰斩（「第二轮会失败」→
      「第二轮会」），且整行只占 95 列仍被判超 112 字节阈值，白丢 17 列。
      R-B62 加入失败原因段后 LS 变长，把这个既有缺陷顶到台面上。
      段优先级（裁决 R1/R2 的延伸）：**指导下一步动作的段优先于计数段**——
      失败原因 > 统计 > 尾缀。首行让位（它是可推断的，原因不可推断）。 }
    LSegs := kHint;
    if Nodes[ARoot].TurnFailed or Nodes[ARoot].TurnCancelled then
      LSegs := '';   { R-B62c/R-B81：失败/取消根无可展开内容，不挂死路尾缀。 }
    if Nodes[ARoot].TurnCancelled then
      LSegs := kCancelSeg;   { 取消标记是唯一有信息量的段，优先保留 }
    if LStats.TokensUsed > 0 then
      LSegs := ' · ' + FormatTokensCompact(LStats.TokensUsed) + ' tok' + LSegs;
    if LStats.FailedTools > 0 then
      LSegs := ' · ' + IntToStr(LStats.FailedTools) + '✗' + kTreeFailAction +
        LSegs;
    if LStats.Tools > 0 then
      LSegs := ' · ' + IntToStr(LStats.Tools) + ' 工具' + LSegs;
    if LStats.Nodes > 1 then
      LSegs := ' · ' + IntToStr(LStats.Nodes - 1) + ' 响应' + LSegs;
    { 尾缀预算超了就先丢尾缀（「Enter 展开」在无内容可展时是误导）。 }
    if Integer(StringDisplayWidth(LSegs)) > AMaxWidth then
      LSegs := '';
    { 失败原因段单独按剩余列预算裁剪，保证它在窄窗里也留下可读前缀
      （「HTTP 0」「connect failed」这类分类词在前半段）。 }
    LLimit := AMaxWidth - Integer(StringDisplayWidth(LSegs));
    if Nodes[ARoot].TurnFailed and (LLimit > 8) then
      LSegs := ' · ✗ 失败: ' +
        TuiEllipsize(Nodes[ARoot].TurnFailText, LLimit - 1) + LSegs;
    LLimit := AMaxWidth - Integer(StringDisplayWidth(LSegs));
    if LLimit >= 5 then
      Result := '❯ ' + TuiEllipsize(LMsg, LLimit - 2) + LSegs
    else
      { 补刀：恒保宽 + UTF-8 安全（窄窗不裂多字节序列；
        宽容不下首 rune 时回空串，有效性优先于非空）。 }
      Result := TuiEllipsize(LFull, AMaxWidth);
    Exit;
  end;
  Result := LFull;
end;

{ 工具调用 id → 名字 配对表（assistant pkToolUse 全扫一次） }
type
  TToolCallPair = record
    Id: string;
    Name: string;
  end;

function LCollectToolCalls(const ASnap: TSessionSnapshot;
  out ACalls: array of TToolCallPair): Integer;
var
  LI, LJ: Integer;
  LUse: TToolCallArray;
begin
  Result := 0;
  for LI := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    LUse := CollectToolUses(ASnap.Messages[LI]);
    for LJ := 0 to System.Length(LUse) - 1 do
      if Result < System.Length(ACalls) then
      begin
        ACalls[Result].Id := LUse[LJ].Id;
        ACalls[Result].Name := LUse[LJ].Name;
        Inc(Result);
      end;
  end;
end;

function TuiBuildTree(const ASnap: TSessionSnapshot): TResponseTree;
var
  LI, LJ: Integer;
  LNode: TResponseNode;
  LBlock: Integer;
  LCur: Integer;
  LCalls: array of TToolCallPair;
  LCallN: Integer;
  LUse: TToolResultArray;
  LCallId: string;
  LHasSeg: Boolean;
  LVal: string;
begin
  Result := Default(TResponseTree);
  LBlock := 0;
  LCur := -1;
  System.SetLength(LCalls, System.Length(ASnap.Messages) * 8);
  LCallN := LCollectToolCalls(ASnap, LCalls);

  for LI := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    LNode := Default(TResponseNode);
    case ASnap.Messages[LI].Role of
      mrUser:
        begin
          LNode.Kind := rkRoot;
          { R-B62：失败归属标记（快照只指向一轮，其余轮不受影响）。 }
          if (ASnap.ErrorAtMsgId <> '') and
            (ASnap.Messages[LI].Id = ASnap.ErrorAtMsgId) then
          begin
            LNode.TurnFailed := True;
            LNode.TurnFailText := ASnap.ErrorText;
          end;
        end;
      mrAssistant:
        if ASnap.Messages[LI].Phase = mpFinalAnswer then
          LNode.Kind := rkFinal
        else
          LNode.Kind := rkCommentary;
      mrTool:
        begin
          LNode.Kind := rkTool;
          LUse := CollectToolResults(ASnap.Messages[LI]);
          if System.Length(LUse) > 0 then
          begin
            LNode.Failed := not LUse[0].Ok;
            LCallId := LUse[0].Id;
          end;
        end;
      else
        Continue;   { mrSystem 等不进树 }
    end;
    LNode.Id := ASnap.Messages[LI].Id;
    LNode.TokensUsed := ASnap.Messages[LI].Budget.TokensUsed;
    if LNode.Kind = rkRoot then
      for LJ := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
        if (ASnap.Messages[LI].Parts[LJ].Kind = pkText) and
          (ASnap.Messages[LI].Parts[LJ].Text <> '') then
        begin
          { R-B63：首行上限按**显示列**。旧写法 System.Copy(…, 1, 40) 按字节切：
            40 字节对纯中文只有 13 个字（26 列），白丢 14 列；更糟的是会把
            多字节字符**切成半个**产生非法 UTF-8（下游 UTF8SafeTruncate
            二次截断掩盖了乱码，但 FirstLine 字段本身已坏）。 }
          LNode.FirstLine := TuiEllipsize(ASnap.Messages[LI].Parts[LJ].Text,
            kFirstLineCols);
          Break;
        end;
    LNode.BlockFirst := LBlock;
    LNode.BlockLast := LBlock + MessageBlockCount(ASnap.Messages[LI]) - 1;
    Inc(LBlock, MessageBlockCount(ASnap.Messages[LI]));

    { S43：SearchText 全文拼装——part 间 #10（空贡献跳过、不产生空段）；
      pkToolUse 只拼 Name（不拼 Input）、pkToolResult 按 Ok 拼 Text/失败拼 Error、
      pkImage 跳过；不截断（匹配面与 FirstLine 40 字显示截断刻意分离） }
    LHasSeg := False;
    LNode.SearchText := '';
    for LJ := 0 to System.Length(ASnap.Messages[LI].Parts) - 1 do
    begin
      case ASnap.Messages[LI].Parts[LJ].Kind of
        pkText, pkThinking:
          LVal := ASnap.Messages[LI].Parts[LJ].Text;
        pkToolUse:
          LVal := ASnap.Messages[LI].Parts[LJ].ToolUse.Name;
        pkToolResult:
          if ASnap.Messages[LI].Parts[LJ].ToolResult.Ok then
            LVal := ASnap.Messages[LI].Parts[LJ].ToolResult.Text
          else
            LVal := ASnap.Messages[LI].Parts[LJ].ToolResult.Error;
        pkImage:
          LVal := '';
      end;
      if LVal <> '' then
      begin
        if LHasSeg then
          LNode.SearchText := LNode.SearchText + #10;
        LNode.SearchText := LNode.SearchText + LVal;
        LHasSeg := True;
      end;
    end;

    if LNode.Kind = rkRoot then
      LCur := System.Length(Result.Nodes)
    else if LCur < 0 then
    begin
      { 快照以响应开头 → 合成隐式根（不占块，显示「… 续」） }
      LCur := System.Length(Result.Nodes);
      System.SetLength(Result.Nodes, LCur + 1);
      Result.Nodes[LCur].Id := LNode.Id;
      Result.Nodes[LCur].Kind := rkRoot;
      Result.Nodes[LCur].ToolName := '… 续';
      Result.Nodes[LCur].BlockFirst := LNode.BlockFirst;
      Result.Nodes[LCur].BlockLast := LNode.BlockFirst - 1;
      System.SetLength(Result.RootIndex, System.Length(Result.RootIndex) + 1);
      Result.RootIndex[System.Length(Result.RootIndex) - 1] := LCur;
    end;

    if LNode.Kind = rkTool then
    begin
      { call id 配对工具名（配对失败 → 显示 call id） }
      for LJ := 0 to LCallN - 1 do
        if LCalls[LJ].Id = LCallId then
        begin
          LNode.ToolName := LCalls[LJ].Name;
          Break;
        end;
      if LNode.ToolName = '' then
        LNode.ToolName := LCallId;
    end;

    if LNode.Kind = rkRoot then
    begin
      System.SetLength(Result.RootIndex, System.Length(Result.RootIndex) + 1);
      Result.RootIndex[System.Length(Result.RootIndex) - 1] :=
        System.Length(Result.Nodes);
    end;
    System.SetLength(Result.Nodes, System.Length(Result.Nodes) + 1);
    Result.Nodes[System.Length(Result.Nodes) - 1] := LNode;

    { R-B82 MC2b：中断标记来自**持久消息**（assistant.Cancelled），归属=该
      消息所在的当前根；跨下一轮/重启都在，且不会错标其他轮。旧 R-B81 的
      瞬态 State 判据保留在下方作 legacy 档回退。 }
    if ((LNode.Kind = rkCommentary) or (LNode.Kind = rkFinal)) and
      ASnap.Messages[LI].Cancelled and (LCur >= 0) then
      Result.Nodes[LCur].TurnCancelled := True;
  end;

  { R-B81：取消留痕。快照 State='Cancelled' 只表示「最后那一轮被取消」
    （取消只能发生在在飞轮），所以标记落在最后一个根；被取消前的部分回复
    runtime 未落盘（事件流里 Cancelled 之后没有 assistant 的
    message_appended），故这里只能给标记、给不出半截文本。 }
  if (ASnap.State = 'Cancelled') and
    (System.Length(Result.RootIndex) > 0) then
    Result.Nodes[Result.RootIndex[System.Length(Result.RootIndex) - 1]]
      .TurnCancelled := True;
end;

function TResponseTree.NodeCount: Integer;
begin
  Result := System.Length(Nodes);
end;

{ 子树首个失败工具节点（S39 错误路径导航）：[ARoot, 下一根) 内第一个
  rkTool 且 Failed；无失败/越界 → -1 }
function FirstFailedTool(const ATree: TResponseTree; ARoot: Integer): Integer;
var
  LI, LEnd: Integer;
begin
  Result := -1;
  if (ARoot < 0) or (ARoot >= System.Length(ATree.Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ARoot + 1 to LEnd - 1 do
    if (ATree.Nodes[LI].Kind = rkTool) and ATree.Nodes[LI].Failed then
      Exit(LI);
end;

{ S43 子树搜索：命中下标集按块序输出（[ARoot, 下一根)）；
  匹配面=SearchText + 仅 rkTool 并入 ToolName；UTF8ToLower 折叠后连续子串 Pos、
  零评分零排序；ARoot<0（含 -1 文档占位）恒 0 命中；V 容量写保护返回总数 }
function TuiSearchTree(const ATree: TResponseTree; ARoot: Integer;
  const AQuery: string; out V: array of Integer): Integer;
var
  LI, LEnd, LN: Integer;
  LQuery, LText: string;
begin
  Result := 0;
  if (ARoot < 0) or (ARoot >= System.Length(ATree.Nodes)) then
    Exit;
  if Trim(AQuery) = '' then
    Exit;   { 空查询短路：规避 Pos('', …) 恒命中的歧义 }
  LQuery := UTF8ToLower(Trim(AQuery));   { 查询折叠提循环外一次 }
  LEnd := ARoot + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  LN := 0;
  for LI := ARoot to LEnd - 1 do
  begin
    LText := ATree.Nodes[LI].SearchText;
    if ATree.Nodes[LI].Kind = rkTool then
      LText := LText + #10 + ATree.Nodes[LI].ToolName;
    if (LText <> '') and
      (System.Pos(LQuery, UTF8ToLower(LText)) > 0) then
    begin
      if LN < System.Length(V) then
        V[LN] := LI;
      Inc(LN);
    end;
  end;
  Result := LN;
end;

{ S44：diff 记录构造 }
function DiffItem(AOp: TuiDiffOp; const AName: string; AOk: Boolean;
  ANode: Integer): TuiDiffItem;
begin
  Result := Default(TuiDiffItem);
  Result.Op := AOp;
  Result.ToolName := AName;
  Result.Ok := AOk;
  Result.Node := ANode;
end;

{ S44：子树工具序列对比——公共前后缀剥离 + 中缀 LCS DP（Int32 全表 O(nm)）
  逆序回溯反转得左序；中缀 n·m>1e6 降级『左删+右增』零虚假 =（近似）。
  对比面=仅 rkTool (ToolName, Ok=not Failed) 精确相等（无折叠）；隐式根无记录。 }
function TuiDiffSubtree(const ATree: TResponseTree; ALeft, ARight: Integer;
  out V: array of TuiDiffItem): TuiDiffStats;
var
  L, R: array of Integer;   { 两侧 rkTool 节点下标序列（块序） }
  LOut: array of TuiDiffItem;  { 收集段（逆序），末尾反转写 V }
  LN, RN, K, LI: Integer;
  I, J, NI, NJ, LW, W, LC: Integer;
  DP: array of Int32;
  LProd: Int64;
  LEnd: Integer;
begin
  Result := Default(TuiDiffStats);
  if (ALeft < 0) or (ALeft >= System.Length(ATree.Nodes)) or
    (ARight < 0) or (ARight >= System.Length(ATree.Nodes)) then
    Exit;
  { 左侧 rkTool 序列 }
  LN := 0;
  System.SetLength(L, System.Length(ATree.Nodes));
  LEnd := ALeft + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ALeft to LEnd - 1 do
    if ATree.Nodes[LI].Kind = rkTool then
    begin
      L[LN] := LI;
      Inc(LN);
    end;
  { 右侧 rkTool 序列 }
  RN := 0;
  System.SetLength(R, System.Length(ATree.Nodes));
  LEnd := ARight + 1;
  while (LEnd < System.Length(ATree.Nodes)) and
    (ATree.Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  for LI := ARight to LEnd - 1 do
    if ATree.Nodes[LI].Kind = rkTool then
    begin
      R[RN] := LI;
      Inc(RN);
    end;
  Result.LeftTools := LN;
  Result.RightTools := RN;
  System.SetLength(LOut, LN + RN + 1);
  LC := 0;
  { 公共前缀剥离（doKeep 正序段，末尾先写 V；Kept 计数）
    D-T7 冻结：故意各一（元素域=rkTool 节点 ToolName/Failed，非字符串；
    与 SessionsText/export 字符串版域不同，硬抽需泛型回调，不做）。 }
  K := 0;
  while (K < LN) and (K < RN) and
    (ATree.Nodes[L[K]].ToolName = ATree.Nodes[R[K]].ToolName) and
    (ATree.Nodes[L[K]].Failed = ATree.Nodes[R[K]].Failed) do
  begin
    Inc(Result.Kept);
    Inc(K);
  end;
  { 公共后缀剥离（逆序暂存 doKeep，末尾反转保左序） }
  I := LN - 1;
  J := RN - 1;
  while (I >= K) and (J >= K) and
    (ATree.Nodes[L[I]].ToolName = ATree.Nodes[R[J]].ToolName) and
    (ATree.Nodes[L[I]].Failed = ATree.Nodes[R[J]].Failed) do
  begin
    LOut[LC] := DiffItem(doKeep, ATree.Nodes[L[I]].ToolName,
      not ATree.Nodes[L[I]].Failed, L[I]);
    Inc(LC);
    Inc(Result.Kept);
    Dec(I);
    Dec(J);
  end;
  { 中缀 [K..I] vs [K..J] }
  NI := I - K + 1;
  NJ := J - K + 1;
  if NI < 0 then
    NI := 0;
  if NJ < 0 then
    NJ := 0;
  LProd := Int64(NI) * NJ;
  { D-T5/D-T7 互链阈值：改值改 version.CODE888_DIFF_DEGRADE_PROD，四处同改；见规则18。 }
  if LProd > CODE888_DIFF_DEGRADE_PROD then
  begin
    { 降级（近似）：中缀整体『右增逆序 + 左删逆序』——反转后得
      左删正序 + 右增正序（零虚假 =） }
    for LI := J downto K do
    begin
      LOut[LC] := DiffItem(doAdd, ATree.Nodes[R[LI]].ToolName,
        not ATree.Nodes[R[LI]].Failed, R[LI]);
      Inc(LC);
      Inc(Result.Added);
    end;
    for LI := I downto K do
    begin
      LOut[LC] := DiffItem(doDrop, ATree.Nodes[L[LI]].ToolName,
        not ATree.Nodes[L[LI]].Failed, L[LI]);
      Inc(LC);
      Inc(Result.Dropped);
    end;
  end
  else if (NI > 0) and (NJ > 0) then
  begin
    System.SetLength(DP, (NI + 1) * (NJ + 1));
    for I := 1 to NI do
      for J := 1 to NJ do
      begin
        LW := DP[(I - 1) * (NJ + 1) + J];
        if DP[I * (NJ + 1) + J - 1] > LW then
          LW := DP[I * (NJ + 1) + J - 1];
        if (ATree.Nodes[L[K + I - 1]].ToolName = ATree.Nodes[R[K + J - 1]].ToolName) and
          (ATree.Nodes[L[K + I - 1]].Failed = ATree.Nodes[R[K + J - 1]].Failed) then
        begin
          W := DP[(I - 1) * (NJ + 1) + J - 1] + 1;
          if W > LW then
            LW := W;
        end;
        DP[I * (NJ + 1) + J] := LW;
      end;
    { 逆序回溯（guard i>0 and j>0 防 DP[-1] 越界） }
    I := NI;
    J := NJ;
    while (I > 0) and (J > 0) do
    begin
      if (ATree.Nodes[L[K + I - 1]].ToolName = ATree.Nodes[R[K + J - 1]].ToolName) and
        (ATree.Nodes[L[K + I - 1]].Failed = ATree.Nodes[R[K + J - 1]].Failed) then
      begin
        LOut[LC] := DiffItem(doKeep, ATree.Nodes[L[K + I - 1]].ToolName,
          not ATree.Nodes[L[K + I - 1]].Failed, L[K + I - 1]);
        Inc(LC);
        Inc(Result.Kept);
        Dec(I);
        Dec(J);
      end
      else if DP[(I - 1) * (NJ + 1) + J] > DP[I * (NJ + 1) + J - 1] then
      begin
        { strict >：tie（如全异单元素）走 add，保证逆序收集反转后左序 }
        LOut[LC] := DiffItem(doDrop, ATree.Nodes[L[K + I - 1]].ToolName,
          not ATree.Nodes[L[K + I - 1]].Failed, L[K + I - 1]);
        Inc(LC);
        Inc(Result.Dropped);
        Dec(I);
      end
      else
      begin
        LOut[LC] := DiffItem(doAdd, ATree.Nodes[R[K + J - 1]].ToolName,
          not ATree.Nodes[R[K + J - 1]].Failed, R[K + J - 1]);
        Inc(LC);
        Inc(Result.Added);
        Dec(J);
      end;
    end;
    while I > 0 do
    begin
      LOut[LC] := DiffItem(doDrop, ATree.Nodes[L[K + I - 1]].ToolName,
        not ATree.Nodes[L[K + I - 1]].Failed, L[K + I - 1]);
      Inc(LC);
      Inc(Result.Dropped);
      Dec(I);
    end;
    while J > 0 do
    begin
      LOut[LC] := DiffItem(doAdd, ATree.Nodes[R[K + J - 1]].ToolName,
        not ATree.Nodes[R[K + J - 1]].Failed, R[K + J - 1]);
      Inc(LC);
      Inc(Result.Added);
      Dec(J);
    end;
  end
  else
  begin
    { 中缀单侧空：剩余全部删/增（先右后左，反转得正序） }
    for LI := J downto K do
    begin
      LOut[LC] := DiffItem(doAdd, ATree.Nodes[R[LI]].ToolName,
        not ATree.Nodes[R[LI]].Failed, R[LI]);
      Inc(LC);
      Inc(Result.Added);
    end;
    for LI := I downto K do
    begin
      LOut[LC] := DiffItem(doDrop, ATree.Nodes[L[LI]].ToolName,
        not ATree.Nodes[L[LI]].Failed, L[LI]);
      Inc(LC);
      Inc(Result.Dropped);
    end;
  end;
  { 输出：前缀 keep（正序，K 个） + 反转逆序收集段 → 左序；V 容量写保护 }
  Result.Total := LC + K;
  LW := 0;
  for LI := 0 to K - 1 do
  begin
    if LW < System.Length(V) then
      V[LW] := DiffItem(doKeep, ATree.Nodes[L[LI]].ToolName,
        not ATree.Nodes[L[LI]].Failed, L[LI]);
    Inc(LW);
  end;
  for LI := LC - 1 downto 0 do
  begin
    if LW < System.Length(V) then
      V[LW] := LOut[LI];
    Inc(LW);
  end;
end;

{ F-series Wave 4c: 本树首行序列（各节点 SearchText 首行，空跳过；
  跨会话文本 diff 的本侧输入，调用方 nodemodal 装配）+ 跨会话文本 diff 纯面
  （会话 A 文本序列 vs 会话 B 文本序列；精确相等 LCS 双面，与 TuiDiffSubtree
  结构面正交；域内纯函数，调用方传两文本数组，Node 恒 -1）。 }
function TreeNodeFirstLines(const ATree: TResponseTree): TStringArray;
var
  LI, N, P: Integer;
  T: string;
begin
  Result := nil;
  N := 0;
  SetLength(Result, System.Length(ATree.Nodes));
  for LI := 0 to System.Length(ATree.Nodes) - 1 do
  begin
    T := ATree.Nodes[LI].SearchText;
    P := Pos(#10, T);
    if P > 0 then
      T := Copy(T, 1, P - 1);
    if T = '' then
      Continue;
    Result[N] := T;
    Inc(N);
  end;
  SetLength(Result, N);
end;

{ F-series Wave 4c: 跨会话文本 diff 纯面实现（与 TuiDiffSubtree 同形：
  公共前后缀剥离 + 中缀 LCS DP，逆序收集反转得左序；中缀 n·m>1e6 降级
  『左删+右增』近似；输出 ToolName=文本行，Ok 恒 True，Node 恒 -1；
  空/容量不足写保护，统计全零/截断计数）。 }
function TuiDiffSessionsText(const ATextsA, ATextsB: array of string;
  out V: array of TuiDiffItem): TuiDiffStats;
var
  LOut: array of TuiDiffItem;
  LN, RN, K, LC: Integer;
  I, J, NI, NJ, LW, W: Integer;
  DP: array of Int32;
  LProd: Int64;
  LI: Integer;
begin
  Result := Default(TuiDiffStats);
  Result.LeftTools := System.Length(ATextsA);
  Result.RightTools := System.Length(ATextsB);
  LN := System.Length(ATextsA);
  RN := System.Length(ATextsB);
  System.SetLength(LOut, LN + RN + 1);
  LC := 0;
  K := 0;
  { D-T7 冻结：前缀剥离故意各一（输出域=TuiDiffItem；
    export 版输出域=TSessionCompareItems，域不同；阈值单源互链已锁，见下）。 }
  while (K < LN) and (K < RN) and (ATextsA[K] = ATextsB[K]) do
  begin
    Inc(Result.Kept);
    Inc(K);
  end;
  I := LN - 1;
  J := RN - 1;
  while (I >= K) and (J >= K) and (ATextsA[I] = ATextsB[J]) do
  begin
    LOut[LC] := DiffItem(doKeep, ATextsA[I], True, -1);
    Inc(LC);
    Inc(Result.Kept);
    Dec(I);
    Dec(J);
  end;
  NI := I - K + 1;
  NJ := J - K + 1;
  if NI < 0 then
    NI := 0;
  if NJ < 0 then
    NJ := 0;
  LProd := Int64(NI) * NJ;
  { D-T5/D-T7 互链阈值：改值改 version.CODE888_DIFF_DEGRADE_PROD，四处同改；见规则18。 }
  if LProd > CODE888_DIFF_DEGRADE_PROD then
  begin
    for LI := J downto K do
    begin
      LOut[LC] := DiffItem(doAdd, ATextsB[LI], True, -1);
      Inc(LC);
      Inc(Result.Added);
    end;
    for LI := I downto K do
    begin
      LOut[LC] := DiffItem(doDrop, ATextsA[LI], True, -1);
      Inc(LC);
      Inc(Result.Dropped);
    end;
  end
  else if (NI > 0) and (NJ > 0) then
  begin
    System.SetLength(DP, (NI + 1) * (NJ + 1));
    for I := 1 to NI do
      for J := 1 to NJ do
      begin
        LW := DP[(I - 1) * (NJ + 1) + J];
        if DP[I * (NJ + 1) + J - 1] > LW then
          LW := DP[I * (NJ + 1) + J - 1];
        if ATextsA[K + I - 1] = ATextsB[K + J - 1] then
        begin
          W := DP[(I - 1) * (NJ + 1) + J - 1] + 1;
          if W > LW then
            LW := W;
        end;
        DP[I * (NJ + 1) + J] := LW;
      end;
    I := NI;
    J := NJ;
    while (I > 0) and (J > 0) do
    begin
      if ATextsA[K + I - 1] = ATextsB[K + J - 1] then
      begin
        LOut[LC] := DiffItem(doKeep, ATextsA[K + I - 1], True, -1);
        Inc(LC);
        Inc(Result.Kept);
        Dec(I);
        Dec(J);
      end
      else if DP[(I - 1) * (NJ + 1) + J] > DP[I * (NJ + 1) + J - 1] then
      begin
        LOut[LC] := DiffItem(doDrop, ATextsA[K + I - 1], True, -1);
        Inc(LC);
        Inc(Result.Dropped);
        Dec(I);
      end
      else
      begin
        LOut[LC] := DiffItem(doAdd, ATextsB[K + J - 1], True, -1);
        Inc(LC);
        Inc(Result.Added);
        Dec(J);
      end;
    end;
    while I > 0 do
    begin
      LOut[LC] := DiffItem(doDrop, ATextsA[K + I - 1], True, -1);
      Inc(LC);
      Inc(Result.Dropped);
      Dec(I);
    end;
    while J > 0 do
    begin
      LOut[LC] := DiffItem(doAdd, ATextsB[K + J - 1], True, -1);
      Inc(LC);
      Inc(Result.Added);
      Dec(J);
    end;
  end
  else
  begin
    for LI := J downto K do
    begin
      LOut[LC] := DiffItem(doAdd, ATextsB[LI], True, -1);
      Inc(LC);
      Inc(Result.Added);
    end;
    for LI := I downto K do
    begin
      LOut[LC] := DiffItem(doDrop, ATextsA[LI], True, -1);
      Inc(LC);
      Inc(Result.Dropped);
    end;
  end;
  Result.Total := LC + K;
  LW := 0;
  for LI := 0 to K - 1 do
  begin
    if LW < System.Length(V) then
      V[LW] := DiffItem(doKeep, ATextsA[LI], True, -1);
    Inc(LW);
  end;
  for LI := LC - 1 downto 0 do
  begin
    if LW < System.Length(V) then
      V[LW] := LOut[LI];
    Inc(LW);
  end;
end;

{ S41 折叠持久化辅助：按树过滤折叠根 Id 集——保留树中 rkRoot 存在的
  Id（含隐式根），保输入序、去重、剔空串/陈旧 Id。恢复时陈旧 Id 因
  跨快照重建不再存在而自动失效；调用方（session.RestoreFoldIds）用
  替换语义落回 FoldTree。 }
function FilterExistingRootIds(const ATree: TResponseTree;
  const AIds: array of string): TuiRootIdArray;
var
  LI, LJ, LN: Integer;
  LFound: Boolean;
begin
  Result := nil;
  LN := 0;
  for LI := 0 to System.Length(AIds) - 1 do
  begin
    if AIds[LI] = '' then
      Continue;
    { 去重（线性；折叠集小）。for 结束后循环变量未定义（FPC），
      显式 found 标志判定。 }
    LFound := False;
    for LJ := 0 to LN - 1 do
      if Result[LJ] = AIds[LI] then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    { 树中是否有 rkRoot 携带该 Id }
    LFound := False;
    for LJ := 0 to System.Length(ATree.Nodes) - 1 do
      if (ATree.Nodes[LJ].Kind = rkRoot) and
        (ATree.Nodes[LJ].Id = AIds[LI]) then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
      Continue;
    System.SetLength(Result, LN + 1);
    Result[LN] := AIds[LI];
    Inc(LN);
  end;
end;

function TResponseTree.RootCount: Integer;
begin
  Result := System.Length(RootIndex);
end;

{ 块 → 根节点（Nodes 下标）：RootIndex 内 BlockFirst 单调 → 二分 }
function TResponseTree.RootOf(ABlockIndex: Integer): Integer;
var
  LLo, LHi, LMid: Integer;
begin
  Result := -1;
  if System.Length(RootIndex) = 0 then
    Exit;
  LLo := 0;
  LHi := System.Length(RootIndex) - 1;
  while LLo <= LHi do
  begin
    LMid := (LLo + LHi) div 2;
    if Nodes[RootIndex[LMid]].BlockFirst <= ABlockIndex then
    begin
      Result := RootIndex[LMid];
      LLo := LMid + 1;
    end
    else
      LHi := LMid - 1;
  end;
end;

{ 子树节点下标集（根 + 后代；按块序连续区间 [ARoot, 下一根)） }
function TResponseTree.SubtreeOf(ARoot: Integer;
  out V: array of Integer): Integer;
var
  LI, LEnd, LN: Integer;
begin
  Result := 0;
  if (ARoot < 0) or (ARoot >= System.Length(Nodes)) then
    Exit;
  LEnd := ARoot + 1;
  while (LEnd < System.Length(Nodes)) and (Nodes[LEnd].Kind <> rkRoot) do
    Inc(LEnd);
  LN := 0;
  for LI := ARoot to LEnd - 1 do
  begin
    if LN < System.Length(V) then
      V[LN] := LI;
    Inc(LN);
  end;
  Result := LN;
end;

end.
