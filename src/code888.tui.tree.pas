unit code888.tui.tree;

{**
 * 消息响应树（TREE.md M13·S22）。
 *
 * 一条用户消息 → 其全部响应（思考/工具调用/工具结果/子代理/最终答复）的
 * 父子归属——派生索引结构：纯函数构建，协议/块流零改动。
 *
 * 数据源：TSessionSnapshot（不可变深快照）。节点块范围由
 * TScrollbackModel.MessageBlockCount 派生（分裂规则与块投影一致）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.text.conv,
  nextpas.core.text.unicode,
  code888.protocol,
  code888.session,
  code888.tui.scrollback,
  code888.tui.scrollback.types,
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
  中缀 n·m>1_000_000（≈4MB）→ 降级『左删+右增』零虚假 =（近似）；
  输出左序（doKeep/doDrop 的 Node=左侧 Nodes 下标、doAdd=右侧）；
  记录数≤左n+右m；ALeft/ARight 任一 <0 或 ≥NodeCount → Default 全零且 V 零写入；
  V 容量不足写保护截断、返回总数 }
function TuiDiffSubtree(const ATree: TResponseTree; ALeft, ARight: Integer;
  out V: array of TuiDiffItem): TuiDiffStats;

{ S41 折叠恢复辅助：按树过滤折叠根 Id 集（保序去重、剔陈旧/空串；
  隐式根同为 rkRoot 参与匹配） }
function FilterExistingRootIds(const ATree: TResponseTree;
  const AIds: array of string): TuiRootIdArray;

{ S42：单遍聚合子树统计；[ARoot, 下一根)；ARoot<0 或 ≥NodeCount → Default（全零） }
function SubtreeStats(const ATree: TResponseTree; ARoot: Integer): TSubtreeStats;

{ S42：token 紧凑展示（对齐 codex helpers.rs：≥1000 就近舍入（0.5 进位，half-up）、
  分级 K/M/B/T、后缀大写；999999 → '1000K' 属预期进位；负值钳 0） }
function FormatTokensCompact(const AValue: Int64): string;

{ D3 全局圈导航纯逻辑：根序列 → 环 tick（钟面 12 位；超限均匀分桶，
  桶内最重状态 failed > active > done；跳转取桶首根）。
  环几何：Rx=4/Ry=2（cell；行高约 2 倍列宽，视觉正圆），9×5。
  命中：精确格优先，否则最近（平方 ≤2），否则 -1。 }
const
  kNavMaxTicks = 12;
  kNavRadiusX = 4;
  kNavRadiusY = 2;
  kNavWidth = 9;
  kNavHeight = 5;

type
  TNavTick = record
    FirstPos, LastPos: Integer;  { RootIndex 位区间（1:1 时相等） }
    State: TReqSpanState;        { 桶内最重状态 }
  end;
  TNavTickArray = array of TNavTick;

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

{ S42：token 紧凑展示——纯整数 half-up（就近舍入、0.5 进位），避免 FPU 平局模式
  不确定性；仅用 nextpas.core.text.conv.IntToStr + System 原语，零 RTL、零 core 反哺；单源 CODE888_TUI_TOKENS_D* }
function FormatTokensCompact(const AValue: Int64): string;
const
  kD1 = CODE888_TUI_TOKENS_D1;
  kD2 = CODE888_TUI_TOKENS_D2;
  kD3 = CODE888_TUI_TOKENS_D3;
  kD4 = CODE888_TUI_TOKENS_D4;
var
  LDiv, LV: Int64;
  LInt, LDec, LTenth: Int64;
  LSuffix: string;
begin
  if AValue <= 0 then
    Exit('0');
  if AValue < kD1 then
    Exit(IntToStr(AValue));
  LSuffix := 'K';
  LDiv := kD1;
  if AValue >= kD4 then
  begin
    LSuffix := 'T';
    LDiv := kD4;
  end
  else if AValue >= kD3 then
  begin
    LSuffix := 'B';
    LDiv := kD3;
  end
  else if AValue >= kD2 then
  begin
    LSuffix := 'M';
    LDiv := kD2;
  end;
  { 小数位：值 ≥ 100*LDiv→0 位；≥10*LDiv→1 位；否则 2 位 }
  if AValue >= 100 * LDiv then
    LV := (AValue + (LDiv div 2)) div LDiv
  else if AValue >= 10 * LDiv then
    LV := (AValue * 10 + (LDiv div 2)) div LDiv
  else
    LV := (AValue * 100 + (LDiv div 2)) div LDiv;
  { LV 现在带 d 位小数（d=0/1/2）的整数；拆整数与小数部分 }
  case LDiv of
    kD2, kD3, kD4:
      if AValue < 100 * LDiv then
      begin
        { d=1（值 [10,100)*LDiv） 或 d=2（值 <10*LDiv） }
        if AValue < 10 * LDiv then
        begin
          LInt := LV div 100;
          LDec := LV mod 100;
          LTenth := LDec mod 10;
          if LTenth = 0 then
            LDec := LDec div 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
          begin
            { 保持 2 位小数时 LDec<10 须左补零（closeout issue 1：1050→'1.05K'） }
            if (LTenth <> 0) and (LDec < 10) then
              Result := Result + '.0' + IntToStr(LDec)
            else
              Result := Result + '.' + IntToStr(LDec);
          end;
        end
        else
        begin
          LInt := LV div 10;
          LDec := LV mod 10;
          Result := IntToStr(LInt);
          if LDec <> 0 then
            Result := Result + '.' + IntToStr(LDec);
        end;
      end
      else
        Result := IntToStr(LV);
    else
      { LDiv = kD1（值 [1000,1e6)），同 0-2 位逻辑 }
      if AValue >= 100 * LDiv then
        Result := IntToStr(LV)
      else if AValue >= 10 * LDiv then
      begin
        LInt := LV div 10;
        LDec := LV mod 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
          Result := Result + '.' + IntToStr(LDec);
      end
      else
      begin
        LInt := LV div 100;
        LDec := LV mod 100;
        LTenth := LDec mod 10;
        if LTenth = 0 then
          LDec := LDec div 10;
        Result := IntToStr(LInt);
        if LDec <> 0 then
        begin
          { 保持 2 位小数时 LDec<10 须左补零（closeout issue 1：1050→'1.05K'） }
          if (LTenth <> 0) and (LDec < 10) then
            Result := Result + '.0' + IntToStr(LDec)
          else
            Result := Result + '.' + IntToStr(LDec);
        end;
      end;
  end;
  Result := Result + LSuffix;
end;

{ D3：钟面分桶（1:1 直映；超限 ceil 均匀分桶，桶态最重者胜）+
  参数钟面格（-90° 起顺时针；Rx=4/Ry=2）+ 最近命中 }
function BuildNavTicks(ARootCount: Integer;
  const AStates: array of TReqSpanState): TNavTickArray;
var
  I, J, N, LSize, LFirst, LLast: Integer;
  LState: TReqSpanState;
begin
  Result := nil;
  if ARootCount <= 0 then
    Exit;
  if ARootCount <= kNavMaxTicks then
    N := ARootCount
  else
  begin
    LSize := (ARootCount + kNavMaxTicks - 1) div kNavMaxTicks;
    N := (ARootCount + LSize - 1) div LSize;
  end;
  System.SetLength(Result, N);
  for I := 0 to N - 1 do
  begin
    if ARootCount <= kNavMaxTicks then
    begin
      LFirst := I;
      LLast := I;
    end
    else
    begin
      LFirst := I * LSize;
      LLast := LFirst + LSize - 1;
      if LLast >= ARootCount then
        LLast := ARootCount - 1;
    end;
    LState := rsDone;
    for J := LFirst to LLast do
      if (J >= 0) and (J < System.Length(AStates)) then
        if AStates[J] = rsFailed then
          LState := rsFailed
        else if (AStates[J] = rsActive) and (LState <> rsFailed) then
          LState := rsActive;
    Result[I].FirstPos := LFirst;
    Result[I].LastPos := LLast;
    Result[I].State := LState;
  end;
end;

function NavTickCell(ATick, ACount: Integer; out ADX, ADY: Integer): Boolean;
var
  LAng: Extended;
begin
  Result := False;
  ADX := 0;
  ADY := 0;
  if (ACount <= 0) or (ATick < 0) or (ATick >= ACount) then
    Exit;
  LAng := -Pi / 2 + ATick * Pi / 6;
  ADX := Round(kNavRadiusX * Cos(LAng));
  ADY := Round(kNavRadiusY * Sin(LAng));
  Result := True;
end;

function NavTickAt(ADX, ADY, ACount: Integer): Integer;
var
  I, LDX, LDY, LD2, LBest: Integer;
begin
  Result := -1;
  if ACount <= 0 then
    Exit;
  LBest := MaxInt;
  for I := 0 to ACount - 1 do
  begin
    if not NavTickCell(I, ACount, LDX, LDY) then
      Continue;
    if (LDX = ADX) and (LDY = ADY) then
      Exit(I);
    LD2 := (LDX - ADX) * (LDX - ADX) + (LDY - ADY) * (LDY - ADY);
    if LD2 < LBest then
    begin
      LBest := LD2;
      Result := I;
    end;
  end;
  if LBest > 2 then
    Result := -1;
end;

{ 折叠摘要（1 行）：❯ <用户首行> · N 响应 · K 工具 · F✗ · M tok（Enter 展开）。
  S42：单遍 SubtreeStats 收敛三遍扫描；N=Nodes−1（子树响应数，不含根）；
  AMaxWidth≤0 不裁剪；超宽先截首行段保统计段与尾缀（裁决 R1/R2，不追加省略号） }
function TResponseTree.Summary(ARoot: Integer; AMaxWidth: Integer): string;
const
  kHint = '（Enter 展开）';
var
  LMsg, LSegs, LFull, LS: string;
  LStats: TSubtreeStats;
  LInt, LLimit: Integer;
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
  if System.Length(LMsg) > 40 then
    LMsg := System.Copy(LMsg, 1, 40) + '…';
  LStats := SubtreeStats(Self, ARoot);
  LS := '';
  if LStats.Nodes > 1 then
    LS := LS + ' · ' + IntToStr(LStats.Nodes - 1) + ' 响应';
  if LStats.Tools > 0 then
    LS := LS + ' · ' + IntToStr(LStats.Tools) + ' 工具';
  if LStats.FailedTools > 0 then
    LS := LS + ' · ' + IntToStr(LStats.FailedTools) + '✗';
  if LStats.TokensUsed > 0 then
    LS := LS + ' · ' + FormatTokensCompact(LStats.TokensUsed) + ' tok';
  LFull := '❯ ' + LMsg + LS + kHint;
  if (AMaxWidth > 0) and (System.Length(LFull) > AMaxWidth) then
  begin
    LSegs := LS + kHint;
    LLimit := AMaxWidth - System.Length(LSegs);
    if LLimit >= 5 then
      Result := '❯ ' + System.Copy(LMsg, 1, LLimit - 4) + LSegs
    else
      { 已知边界（closeout issue 6）：LLimit<5 时弃 '❯ ' 头直接拼，
        仍超宽交 SetString 右截断兜底；该路径无门测，仅窄宽极端出现 }
      Result := LMsg + LSegs;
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
  LImplicit: Boolean;
  LUse: TToolResultArray;
  LCallId: string;
  LHasSeg: Boolean;
  LVal: string;
begin
  Result := Default(TResponseTree);
  LBlock := 0;
  LCur := -1;
  LImplicit := False;
  System.SetLength(LCalls, System.Length(ASnap.Messages) * 8);
  LCallN := LCollectToolCalls(ASnap, LCalls);

  for LI := 0 to System.Length(ASnap.Messages) - 1 do
  begin
    LNode := Default(TResponseNode);
    case ASnap.Messages[LI].Role of
      mrUser:
        LNode.Kind := rkRoot;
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
          LNode.FirstLine := ASnap.Messages[LI].Parts[LJ].Text;
          if System.Length(LNode.FirstLine) > 40 then
            LNode.FirstLine := System.Copy(LNode.FirstLine, 1, 40) + '…';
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
      LImplicit := True;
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
  end;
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
  LN, RN, K, LI, RJ: Integer;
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
  { 公共前缀剥离（doKeep 正序段，末尾先写 V；Kept 计数） }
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
  if LProd > 1000000 then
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
