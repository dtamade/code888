unit code888.tui.session.view;

{**
 * 浮层几何 + 显示宽截断单源（session 渲染剥离）。
 * 宽钳制 Min(ScrollW,AMaxW[,AMinW]) + X 居中；CenterBox = Y 居中，
 * BottomBox = Y 底锚 Bottom-H-1；均钳制不越上缘。
 * 截断复用 core 原语；窄路零拷贝直返，宽路一次截断一次拷贝。
 *
 * t17b hub 解耦转接面：session 不再直调 motion/syntax/dirty/img/
 * clipimage/link/app.view/input/review 叶单元实现，一律经本面薄转发
 * （const/out 零拷贝透传，无状态、无资源持有、无异常逃逸）。
 * 对照 grok-build 薄 hub + facet 编排取窄口转发，拒其大而全 Store。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  code888.protocol,
  code888.session,
  code888.tui.app,
  code888.tui.layout,
  code888.tui.theme,
  code888.tui.port,
  code888.tui.keybinds,
  code888.tui.review,
  code888.tui.scrollback.types,
  code888.tui.scrollback.model,
  code888.tui.selection,
  code888.tui.slash,
  code888.tui.render,
  code888.tui.scroll,
  code888.tui.tree,
  code888.tui.complete,
  code888.tui.statusproc,
  code888.tui.img,
  code888.tui.app.view;

type
  { 会话门面类型转出口（与叶单元同 underlying 类型；session 接口保留
    叶单元直引保绿，此处别名仅供字段改名减少 churn，不作 uses 收敛口）。 }
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionSelection = code888.tui.selection.TTextSelection;
  TSessionSlashGroup = code888.tui.slash.TuiSlashGroup;
  TSessionSlashGroupArray = code888.tui.slash.TuiSlashGroupArray;
  TSessionCommandMeta = code888.tui.slash.TuiCommandMeta;
  TSessionCommandMetaArray = code888.tui.slash.TuiCommandMetaArray;
  TSessionScrollHit = code888.tui.scroll.TuiScrollHit;
  TSessionScrollCtrl = code888.tui.scroll.TuiScrollCtrl;
  TSessionScrollRegion = code888.tui.scroll.TuiScrollRegion;
  TSessionScrollState = code888.tui.scroll.TuiScrollState;
  TSessionRenderMermaid = code888.tui.scrollback.types.TRenderMermaid;
  TSessionFoldOptions = code888.tui.scrollback.types.TScrollbackFoldOptions;
  TSessionBlock = code888.tui.scrollback.types.TScrollbackBlock;
  TSessionCompletionArray = code888.tui.complete.TCompletionEntryArray;
  TSessionCompleteDirArray = code888.tui.complete.TDirEntryArray;
  TSessionCompleteEntryArray = code888.tui.complete.TSessionEntryArray;
  TSessionStatusRunner = code888.tui.statusproc.TStatusCmdRunner;
  TSessionLayout = code888.tui.layout.TTuiLayout;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  TSessionNavTicks = code888.tui.tree.TNavTickArray;
  TSessionReqState = code888.tui.scrollback.types.TReqSpanState;
  TSessionTodoArray = code888.tui.app.TTodoItemArray;
  TSessionDiffItem = code888.tui.tree.TuiDiffItem;
  TSessionDiffStats = code888.tui.tree.TuiDiffStats;
  TSessionKeybinds = code888.tui.keybinds.TKeybindMap;
  TSessionRootIds = code888.tui.tree.TuiRootIdArray;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
function ClipToWidth(const S: string; AWidth: Integer): string;
function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;

{ t17b：motion 窄口（session 动画帧/ spinner /呼吸/shimmer 唯一入口）。 }
function SessionViewAnimFrame(ANowSec: Double): QWord;
function SessionViewSpinnerChar(AFrame: QWord): string;
function SessionViewBreathing(AFrame: QWord): Single;
function SessionViewShimmer(AFrame: QWord): Single;
{ 渲染时钟门纯函数（动画开关 ∧ 非拖拽 ∧ turn 活跃；三调用点同谓词）。 }
function SessionViewAnimGate(AAnimEnabled, AScrollDrag,
  ATurnActive: Boolean): Boolean;

{ t17b：dirty 窄口（直写 cell 后的行标记唯一入口）。 }
procedure SessionViewMarkDirty(ABuf: TBuffer; AY: Integer);

{ t17b：link 窄口（零拷贝扫描封装；out 入口恒 nil，直设 64，无复用）。 }
function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;

{ t17b：img/clipimage 窄口（粘贴路径形状/占位符/mime/上限/剪贴板读图）。 }
function SessionViewLooksLikeImagePath(const APaste: string;
  out APath: string): Boolean;
function SessionViewExtractPlaceholders(const AText: string): TTuiImageRefs;
function SessionViewImagePlaceholder(const APath: string;
  ANumber: Integer): string;
function SessionViewImageMimeOfBytes(const AData: TBytes): string;
function SessionViewMaxImageBytes: Integer;
function SessionViewReadClipboardImage: TBytes;
{ 刀 58：mime → 扩展名纯映射（jpeg→.jpg/gif→.gif/webp→.webp/其余→.png；
  与会话直粘旧内联分支逐字节一致）。 }
function SessionViewImageExtOfMime(const AMime: string): string;

{ t17b：view-mode 窄口（session 不直命名 smFollow/smFixed 枚举值）。 }
function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
procedure SessionViewSetFollow(var AView: TTuiViewState);
procedure SessionViewSetFixed(var AView: TTuiViewState);

{ t17b：key 映射窄口（session 不直命名 TTuiInputMap 类型）。 }
function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;
function SessionViewDefaultKeybinds: TKeybindMap;

{ t17b：tree 构造窄口（session 不直引 tree 叶单元实现）。 }
function SessionViewBuildTree(const ASnap: TSessionSnapshot): TResponseTree;

{ t17b：mermaid 设置解析窄口（session 不直引 syntax 叶单元）。 }
function SessionViewParseMermaid(const AValue: string): TRenderMermaid;

{ t17b：selection 纯函数窄口（session 不直引 selection 叶单元）。 }
function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;
function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;
procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);
procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);
procedure SessionViewSelClear(var ASel: TTextSelection);
procedure SessionViewSelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
procedure SessionViewSelLine(const ALine: string; out AStart, ALen: Integer);
function SessionViewSelPos(AX, AY: Integer): TPosition;

{ t17b：review 窄口（复核状态机/补丁/渲染/预览唯一入口）。 }
procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
procedure SessionViewReviewClose(var S: TReviewState);
function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
function SessionViewReviewReversePatch(const S: TReviewState): string;
function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;

{ todo 行语义窄口（状态样式/标记/优先级；门面类型直见，纯映射零拷贝）。 }
function SessionViewTodoStyle(const AStatus: string;
  const ATheme: TSessionTheme): TStyle;
function SessionViewTodoMark(const AStatus: string): string;
function SessionViewTodoPriorityMark(const APriority: string): string;
{ D3 请求终态窄口（根失败/尾根活跃/其余完成；const 树零拷贝）。 }
function SessionViewRootReqState(const ATree: TSessionResponseTree;
  ARootNode, ALastRoot: Integer; ATurnActive: Boolean): TSessionReqState;
{ S22 尾根查找纯函数（Nodes 末个 rkRoot；无 → -1；const 树零拷贝）。 }
function SessionViewLastRoot(const ATree: TSessionResponseTree): Integer;
{ S46 工作台容器判定纯函数（窄断点或矮高类 → 非工作台；const 布局零拷贝）。 }
function SessionViewWorkbenchActive(const ALayout: TSessionLayout): Boolean;
{ B4 待办未完计数纯函数（pending/in_progress 计数；const 零拷贝）。 }
function SessionViewTodoOpenCount(const ATodo: TSessionTodoArray): Integer;
{ S22 折叠成员判定纯函数（id ∈ 折叠集；const 零拷贝）。 }
function SessionViewFoldContains(const AFoldIds: array of string;
  const AId: string): Boolean;
{ 子代理耗时纯函数（running 用当前秒推进；done/failed 用完成时刻；
  负值 clamp 0；与会话行旧内联分支逐字节一致）。 }
function SessionViewSubagentElapsedSec(AIsRunning: Boolean; ANowSec,
  AStartedAt, ADoneAt: Double): Int64;
{ 提示行文本纯函数（常文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewHintText(AWidth: Integer): string;
{ 确认框标题纯函数（doom-loop 展示名映射 + 前缀；截断由调用方按盒宽做）。 }
function SessionViewConfirmTitle(const ATool: string): string;
{ 复核脚注纯函数（Message 非空直显；否则按决策映射；空决策回操作提示）。 }
function SessionViewReviewHint(const AMessage: string;
  ADecision: TReviewDecision): string;
{ 确认框理由行纯函数（原文直出；截断口径仍由调用方 ClipToWidth 单点执行）。 }
function SessionViewConfirmReasonText(const AReason: string): string;
{ 确认框理由输入行纯函数（'> ' + 理由 + 光标；截断仍由调用方单点执行）。 }
function SessionViewConfirmInputText(const AFeedback: string): string;
{ 复核框高纯函数（行数 + 3，下限 5；与旧内联逐字节一致）。 }
function SessionViewReviewBoxHeight(ARowN: Integer): Integer;
{ 侧栏面板标题纯函数（原文 + 按宽截断；字节语义与旧内联一致）。 }
function SessionViewPanelTitleText(const ATitle: string; AWidth: Integer): string;
{ 新内容指示纯函数（▼ N new 回底提示；N<=0 回空串，调用方判非空写行）。 }
function SessionViewUnseenText(AUnseen: Integer): string;
{ 子代理名称列宽纯函数（宽 − 耗时长 − 2，下限 1；与旧内联逐字节一致）。 }
function SessionViewSubagentNameWidth(AWidth, ADurLen: Integer): Integer;
{ 状态行工作台后缀纯函数（预览 + 双空格 + 快捷键提示；与旧内联逐字节一致）。 }
function SessionViewStatusWBText(const APreview: string): string;
{ 状态行截断纯函数（预留动画 7 列，spinner 永不被砍；与旧内联逐字节一致）。 }
function SessionViewStatusTruncated(const AText: string; AAvail: Integer): string;
{ shimmer 扫描带纯函数（band=5；末端钳制文本长；与旧内联逐字节一致）。 }
procedure SessionViewShimmerBand(AShimmer: Single; ATextLen: Integer;
  out ABandPos, AEnd: Integer);
{ 工作台顶边纯函数（标题 + 优化态 + 提示 + 补 ─ 至宽-1；与旧内联逐字节一致）。 }
function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;
{ 工作台底边纯函数（╰ + 补 ─ + ╯；与旧内联逐字节一致）。 }
function SessionViewWorkbenchBottomText(AWidth: Integer): string;
{ 切换条标签纯函数（[name]；与旧内联逐字节一致）。 }
function SessionViewTabLabel(const AName: string): string;

implementation

uses
  nextpas.core.text.width,
  code888.tui.input,
  code888.tui.motion,
  code888.tui.dirty,
  code888.tui.link,
  code888.tui.clipimage;

procedure BoxWidthX(const ALayout: TTuiLayout; AMaxW, AMinW: Integer;
  out ABoxW, AX: Integer);
begin
  ABoxW := ALayout.Scrollback.Width;
  if ABoxW > AMaxW then
    ABoxW := AMaxW;
  if ABoxW < AMinW then
    ABoxW := AMinW;
  AX := ALayout.Scrollback.X + (ALayout.Scrollback.Width - ABoxW) div 2;
  if AX < ALayout.Scrollback.X then
    AX := ALayout.Scrollback.X;
end;

function CenterBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Y +
    (ALayout.Scrollback.Height - ABoxH) div 2;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function BottomBox(const ALayout: TTuiLayout; AMaxW, ABoxH: Integer;
  AMinW: Integer = 0): TRect;
var
  LBoxW, LX, LY: Integer;
begin
  BoxWidthX(ALayout, AMaxW, AMinW, LBoxW, LX);
  LY := ALayout.Scrollback.Bottom - ABoxH - 1;
  if LY < ALayout.Scrollback.Y then
    LY := ALayout.Scrollback.Y;
  Result := TRect.Make(LX, LY, LBoxW, ABoxH);
end;

function ClipToWidth(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
    Result := TruncateToWidth(S, AWidth)
  else
    Result := S;
end;

function ClipToWidthEllipsis(const S: string; AWidth: Integer): string;
begin
  if (S = '') or (AWidth <= 0) then
  begin
    if AWidth <= 0 then
      Exit('');
    Exit(S);
  end;
  if Integer(StringDisplayWidth(S)) > AWidth then
  begin
    { 省略号占一列：先收一列再补 '…'，保证结果显示宽 ≤ AWidth }
    if AWidth <= 1 then
      Exit('…');
    Result := TruncateToWidth(S, AWidth - 1) + '…';
  end
  else
    Result := S;
end;

function SessionViewAnimFrame(ANowSec: Double): QWord;
begin
  Result := Trunc(ANowSec * kMotionFps);
end;

function SessionViewSpinnerChar(AFrame: QWord): string;
begin
  { 每字符 3 字节（kSpinnerFrames UTF-8），按字符取；薄转发零额外状态。 }
  Result := System.Copy(kSpinnerFrames, SpinnerFrame(AFrame) * 3 + 1, 3);
end;

function SessionViewBreathing(AFrame: QWord): Single;
begin
  Result := BreathingT(AFrame);
end;

function SessionViewShimmer(AFrame: QWord): Single;
begin
  Result := ShimmerScan(AFrame);
end;

function SessionViewAnimGate(AAnimEnabled, AScrollDrag,
  ATurnActive: Boolean): Boolean;
begin
  Result := AAnimEnabled and (not AScrollDrag) and ATurnActive;
end;

procedure SessionViewMarkDirty(ABuf: TBuffer; AY: Integer);
begin
  TuiMarkDirty(ABuf, AY);
end;

function SessionViewScanLinks(var ABuf: TBuffer; const ATheme: TTuiTheme;
  const ARoot, AHome: string; AHoverRow, AHoverCol: Integer;
  out AOverlay: TTuiLinkOverlay): Integer;
begin
  SetLength(AOverlay, 64);
  Result := TuiScanLinksHover(ABuf, ATheme, ARoot, AHome,
    AHoverRow, AHoverCol, AOverlay);
  SetLength(AOverlay, Result);
end;

function SessionViewLooksLikeImagePath(const APaste: string;
  out APath: string): Boolean;
begin
  Result := TuiLooksLikeImagePath(APaste, APath);
end;

function SessionViewExtractPlaceholders(const AText: string): TTuiImageRefs;
begin
  Result := TuiExtractImagePlaceholders(AText);
end;

function SessionViewImagePlaceholder(const APath: string;
  ANumber: Integer): string;
begin
  Result := TuiImagePlaceholder(APath, ANumber);
end;

function SessionViewImageMimeOfBytes(const AData: TBytes): string;
begin
  Result := TuiImageMimeOfBytes(AData);
end;

function SessionViewImageExtOfMime(const AMime: string): string;
begin
  if AMime = 'image/jpeg' then
    Result := '.jpg'
  else if AMime = 'image/gif' then
    Result := '.gif'
  else if AMime = 'image/webp' then
    Result := '.webp'
  else
    Result := '.png';
end;

function SessionViewMaxImageBytes: Integer;
begin
  Result := kTuiImageMaxFileBytes;
end;

function SessionViewReadClipboardImage: TBytes;
begin
  Result := ReadClipboardImageBytes;
end;

function SessionViewIsFollow(const AView: TTuiViewState): Boolean;
begin
  Result := AView.Mode = smFollow;
end;

procedure SessionViewSetFollow(var AView: TTuiViewState);
begin
  AView.Mode := smFollow;
end;

procedure SessionViewSetFixed(var AView: TTuiViewState);
begin
  AView.Mode := smFixed;
end;

function SessionViewMapKey(const AKey: TKeyEvent; AViewH: Integer;
  const ABinds: TKeybindMap; out AAction: TTuiAction; out AArg: Int64;
  out AArgStr: string): Boolean;
var
  LMap: TTuiInputMap;
begin
  LMap := TuiMapKeyBinds(AKey, AViewH, ABinds);
  AAction := LMap.Action;
  AArg := LMap.Arg;
  AArgStr := LMap.ArgStr;
  Result := LMap.Handled;
end;

function SessionViewDefaultKeybinds: TKeybindMap;
begin
  Result := DefaultKeybinds;
end;

function SessionViewBuildTree(const ASnap: TSessionSnapshot): TResponseTree;
begin
  Result := TuiBuildTree(ASnap);
end;

function SessionViewParseMermaid(const AValue: string): TRenderMermaid;
begin
  Result := ParseRenderMermaid(AValue);
end;

function SessionViewSelNormalize(const ASel: TTextSelection): TTextSelection;
begin
  Result := SelNormalize(ASel);
end;

function SessionViewSelText(const ALines: array of string;
  const ASel: TTextSelection): string;
begin
  Result := SelText(ALines, ASel);
end;

procedure SessionViewSelBegin(var ASel: TTextSelection; const APos: TPosition);
begin
  SelBegin(ASel, APos);
end;

procedure SessionViewSelExtend(var ASel: TTextSelection; const APos: TPosition);
begin
  SelExtend(ASel, APos);
end;

procedure SessionViewSelClear(var ASel: TTextSelection);
begin
  SelClear(ASel);
end;

procedure SessionViewSelWord(const ALine: string; ACol: Integer;
  out AStart, ALen: Integer);
begin
  SelWord(ALine, ACol, AStart, ALen);
end;

procedure SessionViewSelLine(const ALine: string; out AStart, ALen: Integer);
begin
  SelLine(ALine, AStart, ALen);
end;

function SessionViewSelPos(AX, AY: Integer): TPosition;
begin
  if AX < 0 then
    AX := 0;
  if AY < 0 then
    AY := 0;
  Result := PositionMake(Word(AX), Word(AY));
end;

procedure SessionViewReviewOpen(var S: TReviewState;
  const AHunks: array of TReviewHunk; ADefaultAccept: Boolean);
begin
  ReviewOpen(S, AHunks, ADefaultAccept);
end;

procedure SessionViewReviewClose(var S: TReviewState);
begin
  ReviewClose(S);
end;

function SessionViewReviewKey(var S: TReviewState; AKey: TReviewKey): Boolean;
begin
  Result := ReviewKey(S, AKey);
end;

function SessionViewReviewReversePatch(const S: TReviewState): string;
begin
  Result := ReviewReversePatch(S);
end;

function SessionViewReviewRenderRows(const S: TReviewState): TStringArray;
begin
  Result := ReviewRenderRows(S);
end;

function SessionViewReviewTranscript(const AMsgs: array of TMessage;
  AMaxLines: Integer): TStringArray;
begin
  Result := ReviewTranscriptPreview(AMsgs, AMaxLines);
end;

function SessionViewTodoStyle(const AStatus: string;
  const ATheme: TSessionTheme): TStyle;
begin
  case AStatus of
    'in_progress': Result := ThemeStyleFocus(ATheme);
    'completed', 'cancelled': Result := ThemeStyleDim(ATheme);
    else Result := ThemeStyleSoft(ATheme);
  end;
end;

function SessionViewTodoMark(const AStatus: string): string;
begin
  case AStatus of
    'in_progress': Result := '▶';
    'completed': Result := '✓';
    'cancelled': Result := '✗';
    else Result := '□';
  end;
end;

function SessionViewTodoPriorityMark(const APriority: string): string;
begin
  case APriority of
    'high': Result := '[高]';
    'low': Result := '[低]';
    else Result := '[中]';
  end;
end;

function SessionViewRootReqState(const ATree: TSessionResponseTree;
  ARootNode, ALastRoot: Integer; ATurnActive: Boolean): TSessionReqState;
begin
  if (ATree.Nodes[ARootNode].Failed) or
    (FirstFailedTool(ATree, ARootNode) >= 0) then
    Exit(rsFailed);
  if (ARootNode = ALastRoot) and ATurnActive then
    Exit(rsActive);
  Result := rsDone;
end;

function SessionViewLastRoot(const ATree: TSessionResponseTree): Integer;
var
  LK: Integer;
begin
  Result := -1;
  for LK := 0 to System.Length(ATree.Nodes) - 1 do
    if ATree.Nodes[LK].Kind = rkRoot then
      Result := LK;
end;

function SessionViewWorkbenchActive(const ALayout: TSessionLayout): Boolean;
begin
  Result := (ALayout.Breakpoint <> bpNarrow) and
    (ALayout.HeightClass <> hcShort);
end;

function SessionViewTodoOpenCount(const ATodo: TSessionTodoArray): Integer;
var
  LI: Integer;
begin
  Result := 0;
  for LI := 0 to System.Length(ATodo) - 1 do
    if (ATodo[LI].Status = 'pending') or
       (ATodo[LI].Status = 'in_progress') then
      Inc(Result);
end;

function SessionViewFoldContains(const AFoldIds: array of string;
  const AId: string): Boolean;
var
  LI: Integer;
begin
  Result := False;
  for LI := 0 to System.Length(AFoldIds) - 1 do
    if AFoldIds[LI] = AId then
      Exit(True);
end;

function SessionViewSubagentElapsedSec(AIsRunning: Boolean; ANowSec,
  AStartedAt, ADoneAt: Double): Int64;
begin
  if AIsRunning then
    Result := Trunc(ANowSec - AStartedAt)
  else
    Result := Trunc(ADoneAt - AStartedAt);
  if Result < 0 then
    Result := 0;
end;

function SessionViewHintText(AWidth: Integer): string;
begin
  Result := 'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  if AWidth <= 0 then
    Exit('');
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionViewConfirmTitle(const ATool: string): string;
begin
  if ATool = '__doom_loop__' then
    Result := ' 确认 · doom-loop'
  else
    Result := ' 确认 · ' + ATool;
end;

function SessionViewReviewHint(const AMessage: string;
  ADecision: TReviewDecision): string;
begin
  if AMessage <> '' then
    Exit(AMessage);
  case ADecision of
    rdAccept: Result := 'accepted';
    rdSessionAccept: Result := 'session-accepted';
    rdReject: Result := 'rejected';
    rdAbort: Result := 'aborted';
  else
    Result := 'j/k move · space toggle · y/s/n/esc decide';
  end;
end;

function SessionViewConfirmReasonText(const AReason: string): string;
begin
  Result := AReason;
end;

function SessionViewConfirmInputText(const AFeedback: string): string;
begin
  Result := '> ' + AFeedback + '_';
end;

function SessionViewReviewBoxHeight(ARowN: Integer): Integer;
begin
  Result := ARowN + 3;
  if Result < 5 then
    Result := 5;
end;

function SessionViewPanelTitleText(const ATitle: string; AWidth: Integer): string;
begin
  Result := ATitle;
  if System.Length(Result) > AWidth then
    Result := System.Copy(Result, 1, AWidth);
end;

function SessionViewUnseenText(AUnseen: Integer): string;
begin
  if AUnseen <= 0 then
    Exit('');
  Result := '▼ ' + IntToStr(AUnseen) + ' new（Ctrl+L 回底）';
end;

function SessionViewSubagentNameWidth(AWidth, ADurLen: Integer): Integer;
begin
  Result := AWidth - ADurLen - 2;
  if Result < 1 then
    Result := 1;
end;

function SessionViewStatusWBText(const APreview: string): string;
begin
  Result := APreview + '  ' +
    'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
end;

function SessionViewStatusTruncated(const AText: string; AAvail: Integer): string;
begin
  Result := AText;
  if System.Length(Result) > AAvail - 7 then
    Result := System.Copy(Result, 1, AAvail - 7);
end;

procedure SessionViewShimmerBand(AShimmer: Single; ATextLen: Integer;
  out ABandPos, AEnd: Integer);
begin
  ABandPos := Trunc(AShimmer * ATextLen);
  AEnd := ABandPos + 5;
  if AEnd > ATextLen then
    AEnd := ATextLen;
end;

function SessionViewWorkbenchTopText(AWidth: Integer; AOptimizing: Boolean;
  const AHint: string): string;
begin
  Result := '╭─ 工作台 · composer';
  if AOptimizing then
    Result := Result + ' ■ 优化中';
  if AHint <> '' then
    Result := Result + ' ⓘ ' + AHint;
  Result := Result + ' ─';
  while System.Length(Result) < AWidth - 1 do
    Result := Result + '─';
end;

function SessionViewWorkbenchBottomText(AWidth: Integer): string;
begin
  Result := '╰';
  while System.Length(Result) < AWidth - 1 do
    Result := Result + '─';
  Result := Result + '╯';
end;

function SessionViewTabLabel(const AName: string): string;
begin
  Result := '[' + AName + ']';
end;

end.
