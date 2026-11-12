unit code888.tui.scrollback.types;

{**
 * Scrollback 共享类型（物理拆分 §1）：块/行/折叠/渲染设置
 * 单源类型定义，layout/mermaid/viewport 三门面复用，无循环依赖。
 * 零 FPC RTL —— 只 uses nextpas.core.* + tui facades。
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
  code888.tui.img,
  code888.tui.selection,
  code888.tui.syntax,
  code888.tui.mermaid;

type
  TScrollbackKind = (sbUser, sbAgent, sbToolCall, sbToolResult, sbSystem,
    sbError, sbImage);

const
  kFoldToolResultRows = CODE888_SCROLL_FOLD_TOOL_ROWS;
  kFoldGroupMax = CODE888_SCROLL_FOLD_GROUP_MAX;

type
  TScrollbackImage = record
    Meta: TTuiImageMeta;
    Ref: string;
    Bytes: TBytes;
    FitCols: Integer;
    FitRows: Integer;
  end;

  TBlockLineHint = (
    blhNormal,
    blhDim,
    blhHeader,
    blhDiffAdd,
    blhDiffDel,
    blhDiffInfo,
    blhNote,
    blhNoWrap);

  TMermaidAffordance = record
    Row: Integer;
    Source: string;
  end;

  TRenderMermaid = (rmAuto, rmOn, rmOff);

function ParseRenderMermaid(const AValue: string): TRenderMermaid;
function RenderMermaidToStr(AMode: TRenderMermaid): string;
function TuiShowMermaidAfford(AMode: TRenderMermaid): Boolean;

type
  TScrollbackBlock = record
    Kind: TScrollbackKind;
    MessageId: string;
    Title: string;
    { D5：配对工具名（结果块：ToolUse.Name；空 = 未配对/非工具块）。
      分发键 + 摘要渲染依据；Title 保持原值（调用块名/结果 Id）零回归。 }
    ToolName: string;
    Lines: TAnsiLineArray;
    LineHints: array of TBlockLineHint;
    RowCount: Integer;
    RowOffsets: array of Integer;
    Image: TScrollbackImage;
    MermaidAffords: array of TMermaidAffordance;
    MermaidNodeHits: array of TMermaidNodeHit;
    RawLines: TAnsiLineArray;
    IsThink: Boolean;
    ThinkMs: Int64;
    { P2-169 fade 出生毫秒（渲染时钟口径；<0 = 无时间戳/不淡入）。
      新块由 model/projection 在首次出现时盖章；既有块跨快照重建按 MessageId
      保留（见 projection.TScrollbackProjCache.FBorn）。 }
    BornMs: Int64;
  end;

  { 可增长块表（ProjectMessage 内 EnsureBlockCap 需 SetLength，开放数组参数不允许）。 }
  TScrollbackBlockArray = array of TScrollbackBlock;

  TScrollbackSelRun = record
    ColFrom, ColTo: Integer;
  end;

  TScrollbackViewLine = record
    BlockIndex: Integer;
    Text: AnsiString;
    Hint: TBlockLineHint;
    LogicalLine: Integer;
    SegIdx: Integer;
    SelRuns: array of TScrollbackSelRun;
    Lang: TLangId;
    Tokens: TTuiTokenArray;
  end;

  { S46 请求终态：rsDone 完成 / rsActive 尾部进行中 / rsFailed 含失败工具 }
  TReqSpanState = (rsDone, rsActive, rsFailed);

  TTreeFoldSpan = record
    BlockFrom, BlockTo: Integer;
    Summary: string;
    Collapsed: Boolean;   { S46：True=折叠走摘要行；False=展开走请求窗边框 }
    State: TReqSpanState; { S46：请求终态（header 字形 + 未来渐进弱化依据） }
  end;

  { 折叠 span 数组单源：record 字段与 view.fold 的返回/复用参数同型，
    跨单元 var 传递不产生异构数组类型。 }
  TTreeFoldSpanArray = array of TTreeFoldSpan;

  TScrollbackFoldOptions = record
    ToolResultRows: Integer;
    GroupMax: Integer;
    Expanded: array of Int64;
    TreeSpans: TTreeFoldSpanArray;
    function IsExpanded(AIndex: Integer): Boolean;
  end;

const
  kMermaidButtonText = '[Copy Source]';
  kMermaidButtonCol = CODE888_SCROLL_MERMAID_BUTTON_COL;

  { S46 边框哨兵：LogicalLine = -2 为请求窗边框行（纯视图行）。
    <0 语义：-1 内容型合成行（摘要/'… more'，有文本归属）；
    -2 装饰型合成行（边框，无文本归属，命中链扣减）。既有 <0 守卫全适用。 }
  kChromeLogicalLine = -2;

function TuiMermaidAffordHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
function TuiMermaidAffordIndexOf(const ABlock: TScrollbackBlock;
  ARow: Integer): Integer;
function TuiMermaidNodeHit(const ABlock: TScrollbackBlock;
  ARow, ACol: Integer): Integer;
function TuiIsMermaidAffordRow(const ABlock: TScrollbackBlock;
  ARow: Integer): Boolean;

function StreamThinkHeader(const AThink: string): string;
function TuiThoughtDurationText(AMs: Int64): string;
{ R-B12：工具失败「下一步动作」分类单源（scrollback 纯叶，view 与 session
  子域共用，零越层/零环）。按错误具体原因优先分类；最后才落通用
  PermissionDenied（授权档位）与兜底。真 tmux 判据见 PLAN-realuse-longterm。 }
function TuiToolFailureActionOf(const AError: string): string;

implementation

function ParseRenderMermaid(const AValue: string): TRenderMermaid;
begin
  if AValue = 'on' then
    Result := rmOn
  else if AValue = 'off' then
    Result := rmOff
  else
    Result := rmAuto;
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
  Result := AMode <> rmOff;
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
    Exit;
  Result := System.Copy(AThink, P, Q - P);
  if System.Length(Result) > kMaxHeader then
    Result := System.Copy(Result, 1, kMaxHeader);
end;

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

function TuiToolFailureActionOf(const AError: string): string;
begin
  { 具体原因优先：越根 / 未知工具 / 轮次上限 都带各自明确动作，
    不能被通用的 PermissionDenied / [Authorizing] 前缀抢先命中。 }
  if (System.Pos('outside logical_root', AError) > 0) or
     (System.Pos('outside root', AError) > 0) then
    Exit('action: use a path inside the workspace root');
  { R-B32：workspace 档写白名单拒绝——已在 workspace，再让设 full-access
    会绕过用户自己的收窄；指向白名单本身。 }
  if System.Pos('outside write_allowlist', AError) > 0 then
    Exit('action: write inside tools.write_allowlist or add the path to it in config');
  if System.Pos('unknown tool', AError) > 0 then
    { R-B18：旧 /tools 不在 slash 表（25 项实测），改指真实 /help。 }
    Exit('action: check /help for available tool names');
  if System.Pos('step limit reached', AError) > 0 then
    { R-B21：轮次上限可配（agent.max_rounds，默认 10）+ /continue 真实命令；
      只让「retry」会在同上限下再撞（真 tmux 实测重试 10 轮）。 }
    Exit('action: inspect error above, then /continue or raise agent.max_rounds');
  { R-B15：Exec 权限细分必须先于通用 PermissionDenied——full-access 不豁免
    Exec 白名单（契约 focused-gate § full-access），让用户再设 profile 是
    死循环（真 tmux realuse-r8-screen 实测）。 }
  if System.Pos('command chain not allowed', AError) > 0 then
    Exit('action: run one command per Exec call (no && / ; / | or subshell)');
  if System.Pos('command not in allowlist', AError) > 0 then
    { R-B19：`--allow` 实测只支持 analyze/permission rules
      （`error: --allow/--deny is only supported by analyze and permission rules`），
      TUI 用户只有 config 键 + 重启这一条真路。 }
    Exit('action: add the command to tools.exec_allowlist in config and restart TUI');
  if System.Pos('command in denylist', AError) > 0 then
    Exit('action: command is denied by policy; use another command');
  if System.Pos('empty command', AError) > 0 then
    Exit('action: provide a non-empty command');
  { R-B31：用户主动拒绝（确认盒 Esc/n）不是权限配置问题——full-access
    下 git 风险门也会问，拒绝后让用户再设 full-access 是死循环。指向
    可照做的「重跑 + y/Enter 批准」；必须排在 [Authorizing] 泛化前。 }
  if System.Pos('user denied', AError) > 0 then
    Exit('action: re-run and press y / Enter in the confirmation box to approve');
  if (System.Pos('[Authorizing]', AError) > 0) or
     (System.Pos('not trusted', AError) > 0) or
     (System.Pos('PermissionDenied', AError) > 0) then
    { R-B18：旧文案「(or /profile)」指向不存在的 slash 命令（slash 表 25 项
      实测无 /profile，且无运行时切档 API）——改为可照做的 config + 重启。 }
    Exit('action: set permission.profile=full-access in config and restart TUI');
  Exit('action: inspect error above, then retry or /help');
end;

end.
