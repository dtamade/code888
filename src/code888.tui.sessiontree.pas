{ SESSION-TREE.md §3-§6 纯函数树模型：短名/截断/状态/排序/过滤/行文。
  只读 meta，不扫目录，不持 Session；列表数据源走
  ISnapshotPort.ListRecent（调用方注入），本单元零 I/O。
  T4 三树命名冻结（见 docs/tui/view-ruling.md 三树命名节）：本单元 = 左栏
  会话导航只读（只读 meta 镜像，不承载对话语义）；不改名不改逻辑；
  REMOVAL_IN：无（keep 冻结）。 }
unit code888.tui.sessiontree;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.compare,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.time.date,
  nextpas.core.time.iso8601,
  code888.session.core,
  code888.tui.scrollback.types;

type
  { SESSION-TREE.md §5 四档：工作/空闲/未加载/失败 }
  TTreeSessionState = (tssWorking, tssIdle, tssUnloaded, tssFailed);

  TTreeSession = record
    Id: string;
    Title: string;
    Summary1: string;
    Summary2: string;
    State: TTreeSessionState;
    UpdatedAt: string;
    ProjectKey: string;   { 会话所属项目桶（meta.WorkspaceKey；分组单源） }
    ProjectName: string;  { 项目短名（Root basename；组头行文） }
    { F-series Wave 4b: 分支徽标（ParentSessionId<>'' 即 fork 子，视图加⑂/+N 徽标；
      树深 = parent 链深度 0/1/2（2 封顶，防环深归 2），供左树缩进纯面）。 }
    IsFork: Boolean;
    ForkDepth: Integer;
  end;
  TTreeSessionArray = array of TTreeSession;

  TTreeProject = record
    Key: string;
    ShortName: string;
    Count: Integer;
    Collapsed: Boolean;
  end;
  TTreeProjectArray = array of TTreeProject;

  { 整列行类别：项目头行 1 行；会话块 3 行（标题 + 2 摘要）。 }
  TTreeRowKind = (trkProject, trkSession);

  { 桥接输入：调用方按 meta 逐项供给展示字段（首/末 user 原文、显示时间、
    工具状态、轮数、是否已加载）；本函数只做映射组装 + TreeSort，不 I/O。
    Loaded 由调用方判定（当前会话 / 已打开集合）；非当前一律按 rsDone 即空闲，
    未加载由 Loaded=False 导出；ACurrentRun 只作用于 ACurrentId。 }
  TTreeSessionSource = record
    Meta: TSessionMeta;
    FirstUser, LastUser, DisplayTime, ToolState: string;
    Rounds: Integer;
    Loaded: Boolean;
  end;

const
  { 标题 seed 72 字（session/CONTRACT.md §6.3），摘要同口径；
    视图另按 24 格做显示宽截断，本单元只守字符数不断行。 }
  kTreeTitleChars = 72;
  kTreeSummaryChars = 72;
  { 一个会话固定 3 行（SESSION-TREE.md §2：标题 + 2 行摘要）。 }
  kTreeSessionRows = 3;
  { 左栏几何（SESSION-TREE.md §2，对 design5 左 32 列：内宽 x=1-31）：
    树线 2、状态点/项目名 4、标题与摘要文本 6；chrome 4 行 =
    工具栏 + 空行 + 搜索框 + 空行，内容首行 = y=5。**几何单源放本
    单元**：渲染（sessiontree.view）与鼠标命中（TreeHitTest）同源，
    两处各写一份必然漂移。 }
  kTreeColInnerL = 1;
  kTreeGuideX = 2;
  kTreeBodyX = 4;
  kTreeTextX = 6;
  kTreeChromeRows = 4;
  kTreeSearchRowY = 2;
  { 工具栏标签（design5 y=1 左段 'Agents'）；右段 '[+]' 由渲染分样式落位。 }
  kTreeToolbarLabel = 'Agents';
  { '[+]' 占 3 格（'[' '+' ']'），右端对齐内容右界（滚动条在时让 1 列）。 }
  kTreeNewBtnW = 3;

type
  { 鼠标命中面（SESSION-TREE.md §6 鼠标段；纯几何，零副作用）。
    thkNone = 带内但不可操作（chrome 空行/内容行右侧留白——指针在带内
      即归树，不落到消息面）；thkNew = 工具栏 '[+]'；
    thkSearch = 搜索框行（点按聚焦，锚 grok picker 渲染期记录的
      search_bar 命中区；聚焦后键盘归搜索域，见 SessionTreeSearchKeyOp）；
    thkProject = 项目头（点按折叠/展开，锚 opencode sidebar 插件 ▼/▶
      点按切换）；thkSession = 会话块三行任一行（三行同属一块，锚
    grok list_pane 行级命中：点哪行都是这条会话）；thkScrollTrack =
    滚动条槽位列（拇指/上页/下页由调用方经 TuiScrollCtrl.Hit 判，
    本单元不重算滑块几何）。Project/Session 未命中为 -1。 }
  TTreeHitKind = (thkNone, thkNew, thkSearch, thkProject, thkSession,
    thkScrollTrack);

  TTreeHit = record
    Kind: TTreeHitKind;
    Project: Integer;
    Session: Integer;
    Sub: Integer;   { thkSession 内行号 0/1/2 = 标题/摘要1/摘要2 }
    Y: Integer;     { 命中行的带内局部行号（滚动条 hover 定位用） }
  end;

{ 运行时状态词 → 请求档（工作/空闲/失败）；词表与 app.status 的
  TuiTurnActive 同源判定，空/未知词按 rsDone 收敛（不编造工作态）。 }
function TreeRunStateOf(const AState: string): TReqSpanState;
{ IdentityRoot 取 basename（''/尾部分隔符已处理，缺失回 ''）。 }
function TreeShortName(const AIdentityRoot: string): string;
{ UTF-8 字符数截断，超长加 …（非法序列处止，不抛）。 }
function TreeTruncate(const S: string; AMaxChars: Integer): string;
{ 未加载 → tssUnloaded；rsFailed → tssFailed；rsActive → tssWorking；
  其余 → tssIdle。 }
function TreeState(ALoaded: Boolean; ARun: TReqSpanState): TTreeSessionState;
{ 排序档：工作/失败=0，空闲=1，未加载=2。 }
function TreeRank(AState: TTreeSessionState): Integer;
{ 稳定排序：档升序，同档 UpdatedAt（ISO）降序。 }
procedure TreeSort(var A: TTreeSessionArray);
{ 子串过滤（标题+摘要1+摘要2，大小写无关）；空串全回。 }
function TreeFilter(const A: TTreeSessionArray;
  const Q: string): TTreeSessionArray;
{ meta.Title 优先，空取首条 user 72 字，缺失回退 id。 }
function TreeTitle(const AMeta: TSessionMeta; const AFirstUser: string): string;
{ 摘要2组装：'时间 · N轮 · 工具状态'；ARounds < 0 = 轮数未在只读面供给，
  该段省去（留白优于编造，SESSION-TREE §3）。 }
function TreeSummary2(const ADisplayTime: string; ARounds: Integer;
  const AToolState: string): string;
{ 显示时间：同日 = 'HH:MM'，昨日 = '昨日'，更早 = 'MM-DD'（UTC 日历差
  走 core TDate.DaysUntil；坏串回空串）。口径与 picker 的 TuiPickerMetaText
  一致（today 取 12 位、其余取 6 位）。 }
function TreeDisplayTime(const ANowIso, AUpdatedAt: string): string;
{ 项目行文：'▼ 短名 ·N' / '▶ 短名 ·N'。 }
function TreeProjectHeader(const AShortName: string; ACount: Integer;
  ACollapsed: Boolean): string;
{ 项目行体（去箭头，供视图分样式绘制箭头与名）：'短名 ·N'。 }
function TreeProjectBody(const AShortName: string; ACount: Integer): string;
{ 桥接：Sources 按位映射为 TTreeSession（标题/摘要/状态）后 TreeSort；
  调用方供给展示字段，数据源走 ISnapshotPort.ListRecent（调用方注入）。 }
function TreeBuildSessions(const ACurrentId: string;
  ACurrentRun: TReqSpanState;
  const ASources: array of TTreeSessionSource): TTreeSessionArray;
{ 只读 meta 桥（SESSION-TREE §3：ListRecent 唯一入口，零 I/O）：
  MessageCount=0 剔除（空会话无恢复价值）；标题回退 Id；摘要1 空
  （末条 user 文本未在只读面供给，见 §3 待补字段）；摘要2 = 显示时间 +
  工具状态（当前会话给 AToolState，其余 '未加载'；轮数缺省省去）；
  Loaded = 是否当前会话；Q 非空经 TreeFilter 过滤。 }
function TreeBuildFromMetas(const AMetas: TSessionMetaArray;
  ACurrentId: string; ACurrentRun: TReqSpanState; const ANowIso,
  AToolState, Q: string): TTreeSessionArray;

{ ---- 分支徽标纯面（F-series Wave 4b；parent 链深度 0/1/2 封顶，防环深归 2；
  标题后缀 `⑂`（子）/`⑂⑂`（孙及更深）；调用方按返回后缀拼标题，零 IO） }
type
  TParentEntry = record
    Id: string;
    Parent: string;
  end;
  TParentMap = array of TParentEntry;
function TreeForkBadge(ADepth: Integer): string;
function TreeForkDepthOfSources(const ASources: array of TTreeSessionSource;
  const AId: string): Integer;
function TreeForkDepthOf(const AIdToParent: TParentMap; const AId: string): Integer;

{ ---- 视口/键路纯函数（SESSION-TREE.md §6；三仓对照见 §7） ----
  Sel = 光标会话下标（0..Count-1；空表为 0，渲染以 Count=0 守卫）；
  Top = 首可见行（行号空间 = 整列实绘行，项目头 1 行 + 会话 3 行；
  工具栏/搜索框 chrome 由调用方折算进 AVisH，此处不硬编码）；
  滚动数学复用 TuiScrollCtrl/core IScrollbar（调用方以
  Total=TreeRowsTotal 组 TuiScrollRegion），此处只给 Sel/Top 纯位移，
  不自研几何。 }
{ 会话块行数（每会话固定 3 行；ACount<=0 → 0）。 }
function TreeSessionTotalRows(ACount: Integer): Integer;
{ 视口顶钳制（与 TuiPickerClampTop 同式；ATotal = 整列行数；
  调用方保证 AVisH>=1）。 }
function TreeClampTop(ATop, ATotal, AVisH: Integer): Integer;
{ 按 Id 找下标（未命中 → -1）。 }
function TreeFindId(const A: TTreeSessionArray; const AId: string): Integer;
{ 跨刷新保持（PrevId 命中则跟 Id 走，否则钳制旧 Sel；空表 → 0）。 }
function TreeCarrySel(const A: TTreeSessionArray; ASel: Integer;
  const APrevId: string): Integer;

{ ---- 整列显示模型（SESSION-TREE.md §2：项目头 1 行 + 会话 3 行） ----
  行号空间 = 实际绘制行；会话块连占 3 行。锚 codex resume_picker
  「display model / rendered_height_between」把视口几何从行高算出，
  grok tasks_pane「entries + scroll_offset」先派生显示表再画——本单元
  取同一形状（行高固定 3，故几何为纯算术，无实算）。 }
{ 项目分组（顺序 = 排序后会话里的首现序；Count = 组内会话数；
  Collapsed = ACollapsed 键命中；空组不产出）。 }
function TreeBuildProjects(const ASessions: TTreeSessionArray;
  const ACollapsed: TStringArray): TTreeProjectArray;
{ 组内会话数（按 ProjectKey 过滤，保序计数）。 }
function TreeProjectCount(const ASessions: TTreeSessionArray;
  const AKey: string): Integer;
{ 组内第 APos 个会话的全局下标（越界 → -1）。 }
function TreeProjectIndex(const ASessions: TTreeSessionArray;
  const AKey: string; APos: Integer): Integer;
{ 会话在其项目组内的序号（-1 = 会话越界）。 }
function TreeProjectPos(const ASessions: TTreeSessionArray;
  ASession: Integer): Integer;
{ 整列总行数（折叠项目 1 行；展开 1 + 3×组内会话数）。 }
function TreeRowsTotal(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray): Integer;
{ 会话块首行（未命中 → -1：会话不属于任何组 / 组折叠）。 }
function TreeSessionFirstRow(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray; ASession: Integer): Integer;
{ 行 → 归属（ARow 出界 → trkProject 且 AProject=-1；会话行给 ASub
  0/1/2 = 标题/摘要1/摘要2）。 }
function TreeRowAt(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray; ARow: Integer;
  out AProject, ASession, ASub: Integer): TTreeRowKind;
{ 选中跟随（光标会话块 3 行出窗即平移；会话不在可见组 → 只钳制；
  AVisH = 内容视口行数（不含工具栏/搜索框 chrome））。 }
function TreeFollowTopSession(ACurTop, ASel: Integer;
  const AProjects: TTreeProjectArray; const ASessions: TTreeSessionArray;
  AVisH: Integer): Integer;
{ 光标步进（钳制不回绕；陈旧 Sel 先钳制；空表 → 0）。 }
function TreeMoveSel(ASel, ADelta, ACount: Integer): Integer;
{ 光标翻页（AStep 有符号：正下负上，0 = 仅钳制；调用方按视口行数取步长）。 }
function TreePageSel(ASel, AStep, ACount: Integer): Integer;
{ 光标到首/尾（空表 → 0）。 }
function TreeHomeSel(ACount: Integer): Integer;
function TreeEndSel(ACount: Integer): Integer;

{ ---- 鼠标命中面（SESSION-TREE.md §6 鼠标段；三仓对照见 §7） ----
  坐标一律**树带内局部坐标**（ALocalX = AX - Tree.X，ALocalY = AY - Tree.Y），
  纯几何零副作用：调用方先用上一帧落账的 Tree rect 判带（锚 grok
  PaneAreas::hit_test「按上一帧缓存 rect 判指针落在哪块」），命中面再由
  本单元按 ATop/AVisH 换算行归属（行 → 会话复用 TreeRowAt 单源）。 }
{ 指针 → 命中面（AScrollable = 内容行数 > 视口行数 → 末列为滚动条槽位，
  与渲染同一判据；ALocalW = 树带宽）。带内空白/搜索框占位 = thkNone
  （仍属树带，调用方消费掉，不落到消息面）。 }
function TreeHitTest(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray; ATop, AVisH, ALocalX, ALocalY,
  ALocalW: Integer; AScrollable: Boolean): TTreeHit;
{ 命中面相等（hover 变化判定：不变不重渲，锚 grok hovered_row_id 语义）。 }
function TreeHitEq(const A, B: TTreeHit): Boolean;
{ 滚轮步长（grok list_pane 视口封顶：步长不超过半个视口，小视口不一步
  跨过整屏；AVisH < 1 → 1）。AVisH>=2 时返回 Min(ALines, AVisH div 2)。 }
function TreeWheelLines(ALines, AVisH: Integer): Integer;

implementation

function TreeRunStateOf(const AState: string): TReqSpanState;
var
  LS: string;
begin
  LS := LowerCase(AState);
  if (LS = '') or (LS = 'idle') or (LS = 'cancelled') or
    (LS = 'pausedworkspace') then
    Exit(rsDone);
  if LS = 'failed' then
    Exit(rsFailed);
  Result := rsActive;
end;

function TreeShortName(const AIdentityRoot: string): string;
var
  S: string;
  P: Integer;
begin
  S := AIdentityRoot;
  while (S <> '') and ((S[Length(S)] = '/') or (S[Length(S)] = '\')) do
    Delete(S, Length(S), 1);
  if S = '' then
    Exit('');
  P := LastDelimiter('/\', S);
  if P <= 0 then
    Exit(S);
  Result := Copy(S, P + 1, Length(S) - P);
end;

function TreeTruncate(const S: string; AMaxChars: Integer): string;
var
  LPos, LCount: Integer;
  LDec: TUTF8DecodeResult;
  LBytes: SizeUInt;
begin
  if AMaxChars <= 0 then
    Exit('');
  LBytes := SizeUInt(Length(S));
  if LBytes = 0 then
    Exit('');
  LPos := 0;
  LCount := 0;
  while (SizeUInt(LPos) < LBytes) and (LCount < AMaxChars) do
  begin
    LDec := UTF8Decode(@S[1 + LPos], LBytes - SizeUInt(LPos));
    if LDec.ByteLen = 0 then
      Break;
    Inc(LPos, LDec.ByteLen);
    Inc(LCount);
  end;
  if SizeUInt(LPos) >= LBytes then
    Exit(S);
  Result := Copy(S, 1, LPos) + '…';
end;

function TreeState(ALoaded: Boolean; ARun: TReqSpanState): TTreeSessionState;
begin
  if not ALoaded then
    Exit(tssUnloaded);
  case ARun of
    rsFailed: Exit(tssFailed);
    rsActive: Exit(tssWorking);
  else
    Exit(tssIdle);
  end;
end;

function TreeRank(AState: TTreeSessionState): Integer;
begin
  case AState of
    tssWorking, tssFailed: Exit(0);
    tssIdle: Exit(1);
  else
    Exit(2);
  end;
end;

procedure TreeSort(var A: TTreeSessionArray);
var
  I, J: Integer;
  T: TTreeSession;

  function Before(const L, R: TTreeSession): Boolean;
  var
    RL, RR: Integer;
  begin
    RL := TreeRank(L.State);
    RR := TreeRank(R.State);
    if RL <> RR then
      Exit(RL < RR);
    Result := L.UpdatedAt > R.UpdatedAt;
  end;

begin
  for I := 1 to System.High(A) do
  begin
    T := A[I];
    J := I - 1;
    while (J >= 0) and Before(T, A[J]) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := T;
  end;
end;

function TreeFilter(const A: TTreeSessionArray;
  const Q: string): TTreeSessionArray;
var
  I, N: Integer;
begin
  Result := nil;
  if Q = '' then
  begin
    Result := Copy(A, 0, System.Length(A));
    Exit;
  end;
  N := 0;
  SetLength(Result, System.Length(A));
  for I := 0 to System.High(A) do
    if TextContainsI(A[I].Title, Q) or TextContainsI(A[I].Summary1, Q) or
      TextContainsI(A[I].Summary2, Q) then
    begin
      Result[N] := A[I];
      Inc(N);
    end;
  SetLength(Result, N);
end;

function TreeTitle(const AMeta: TSessionMeta; const AFirstUser: string): string;
begin
  if AMeta.Title <> '' then
    Exit(AMeta.Title);
  if AFirstUser <> '' then
    Exit(TreeTruncate(AFirstUser, kTreeTitleChars));
  Result := AMeta.Id;
end;

function TreeSummary2(const ADisplayTime: string; ARounds: Integer;
  const AToolState: string): string;
begin
  if ARounds < 0 then
  begin
    { 轮数未供给：省去中段，不编造（只读面尚无轮数，见 SESSION-TREE §3） }
    if ADisplayTime = '' then
      Exit(AToolState);
    if AToolState = '' then
      Exit(ADisplayTime);
    Exit(ADisplayTime + ' · ' + AToolState);
  end;
  Result := ADisplayTime + ' · ' + IntToStr(ARounds) + '轮 · ' + AToolState;
end;

function TreeDisplayTime(const ANowIso, AUpdatedAt: string): string;
var
  LNow, LUpd: TDate;
  LDays: Integer;
begin
  Result := '';
  if (Length(AUpdatedAt) < 16) then
    Exit;
  if not TryParseISO8601Date(ANowIso, LNow) then
    Exit;
  if not TryParseISO8601Date(AUpdatedAt, LUpd) then
    Exit;
  LDays := LUpd.DaysUntil(LNow);
  if LDays <= 0 then
    Result := Copy(AUpdatedAt, 12, 5)
  else if LDays = 1 then
    Result := '昨日'
  else
    Result := Copy(AUpdatedAt, 6, 5);
end;

function TreeProjectHeader(const AShortName: string; ACount: Integer;
  ACollapsed: Boolean): string;
begin
  if ACollapsed then
    Result := '▶ ' + TreeProjectBody(AShortName, ACount)
  else
    Result := '▼ ' + TreeProjectBody(AShortName, ACount);
end;

function TreeProjectBody(const AShortName: string; ACount: Integer): string;
begin
  Result := AShortName + ' ·' + IntToStr(ACount);
end;

function TreeBuildSessions(const ACurrentId: string;
  ACurrentRun: TReqSpanState;
  const ASources: array of TTreeSessionSource): TTreeSessionArray;
var
  I: Integer;
  LRun: TReqSpanState;
begin
  Result := nil;
  SetLength(Result, System.Length(ASources));
  for I := 0 to System.High(ASources) do
  begin
    if ASources[I].Meta.Id = ACurrentId then
      LRun := ACurrentRun
    else
      LRun := rsDone;
    Result[I].Id := ASources[I].Meta.Id;
    Result[I].Title := TreeTitle(ASources[I].Meta, ASources[I].FirstUser);
    if ASources[I].LastUser <> '' then
      Result[I].Summary1 := TreeTruncate(ASources[I].LastUser, kTreeSummaryChars)
    else
      Result[I].Summary1 := '';
    Result[I].Summary2 := TreeSummary2(ASources[I].DisplayTime,
      ASources[I].Rounds, ASources[I].ToolState);
    Result[I].State := TreeState(ASources[I].Loaded, LRun);
    Result[I].UpdatedAt := ASources[I].Meta.UpdatedAt;
    Result[I].ProjectKey := ASources[I].Meta.WorkspaceKey;
    Result[I].ProjectName := TreeShortName(ASources[I].Meta.Root);
    { F-series Wave 4b: 分支徽标落账（parent 有值即子，深度经链上溯；
      深度>0 拼徽标后缀，标题语义不变，过滤仍走原 Title/Summary）。 }
    Result[I].IsFork := ASources[I].Meta.ParentSessionId <> '';
    Result[I].ForkDepth := TreeForkDepthOfSources(ASources, ASources[I].Meta.Id);
    if Result[I].ForkDepth > 0 then
      Result[I].Title := Result[I].Title + ' ' + TreeForkBadge(Result[I].ForkDepth);
  end;
  TreeSort(Result);
end;

{ F-series Wave 4b: 分支徽标纯面（0=''；1='⑂'；≥2='⑂⑂'，封顶）。 }
function TreeForkBadge(ADepth: Integer): string;
begin
  if ADepth <= 0 then
    Exit('');
  if ADepth = 1 then
    Exit('⑂');
  Result := '⑂⑂';
end;

{ F-series Wave 4b: parent 链深度（sources 内上溯，断链/环/超 2 即停封顶 2；
  自环一次即 1；纯函数，零 IO）。 }
function TreeForkDepthOfSources(const ASources: array of TTreeSessionSource;
  const AId: string): Integer;
var
  LCur, LParent: string;
  LStep: Integer;

  function FindParent(const AChild: string; out APar: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to System.High(ASources) do
      if ASources[K].Meta.Id = AChild then
      begin
        APar := ASources[K].Meta.ParentSessionId;
        Exit(True);
      end;
    APar := '';
    Result := False;
  end;

begin
  Result := 0;
  if AId = '' then
    Exit;
  if not FindParent(AId, LParent) then
    Exit;
  if LParent = '' then
    Exit;
  Result := 1;
  LCur := LParent;
  for LStep := 1 to 8 do
  begin
    if not FindParent(LCur, LParent) then
      Exit;
    if LParent = '' then
      Exit;
    if LParent = AId then
    begin
      if Result < 2 then
        Result := 2;
      Exit;
    end;
    Inc(Result);
    if Result >= 2 then
      Exit(2);
    LCur := LParent;
  end;
  Result := 2;
end;

{ F-series Wave 4b: map 形深度（供非 sources 调用方；map 内上溯同口径封顶 2）。 }
function TreeForkDepthOf(const AIdToParent: TParentMap; const AId: string): Integer;
var
  LCur, LParent: string;
  LStep: Integer;

  function FindParent(const AChild: string; out APar: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to System.High(AIdToParent) do
      if AIdToParent[K].Id = AChild then
      begin
        APar := AIdToParent[K].Parent;
        Exit(True);
      end;
    APar := '';
    Result := False;
  end;

begin
  Result := 0;
  if AId = '' then
    Exit;
  if not FindParent(AId, LParent) then
    Exit;
  if LParent = '' then
    Exit;
  Result := 1;
  LCur := LParent;
  for LStep := 1 to 8 do
  begin
    if not FindParent(LCur, LParent) then
      Exit;
    if LParent = '' then
      Exit;
    if LParent = AId then
    begin
      if Result < 2 then
        Result := 2;
      Exit;
    end;
    Inc(Result);
    if Result >= 2 then
      Exit(2);
    LCur := LParent;
  end;
  Result := 2;
end;

function TreeBuildFromMetas(const AMetas: TSessionMetaArray;
  ACurrentId: string; ACurrentRun: TReqSpanState; const ANowIso,
  AToolState, Q: string): TTreeSessionArray;
var
  LSources: array of TTreeSessionSource;
  I, N: Integer;
  LLoaded: Boolean;
begin
  SetLength(LSources, System.Length(AMetas));
  N := 0;
  for I := 0 to System.High(AMetas) do
  begin
    if not SessionMetaHasMessages(AMetas[I]) then
      Continue;   { 空会话无恢复价值（与 picker 同口径，谓词单源 core） }
    LLoaded := AMetas[I].Id = ACurrentId;
    LSources[N].Meta := AMetas[I];
    LSources[N].FirstUser := '';
    { 摘要1/轮数取 meta 只读面（写侧派生随 meta 落盘，读侧零 IO；
      旧档缺键 → '' / -1，摘要1 留白、轮数段省去，不编造） }
    LSources[N].LastUser := AMetas[I].LastUserText;
    LSources[N].DisplayTime := TreeDisplayTime(ANowIso, AMetas[I].UpdatedAt);
    LSources[N].Rounds := AMetas[I].Rounds;
    if LLoaded then
      LSources[N].ToolState := AToolState
    else
      LSources[N].ToolState := '未加载';
    LSources[N].Loaded := LLoaded;
    Inc(N);
  end;
  SetLength(LSources, N);
  Result := TreeFilter(TreeBuildSessions(ACurrentId, ACurrentRun, LSources), Q);
end;

function TreeSessionTotalRows(ACount: Integer): Integer;
begin
  if ACount <= 0 then
    Exit(0);
  Result := ACount * kTreeSessionRows;
end;

function TreeMoveSel(ASel, ADelta, ACount: Integer): Integer;
begin
  if ACount <= 0 then
    Exit(0);
  if ASel < 0 then
    ASel := 0
  else if ASel > ACount - 1 then
    ASel := ACount - 1;
  Result := ASel + ADelta;
  if Result < 0 then
    Result := 0
  else if Result > ACount - 1 then
    Result := ACount - 1;
end;

function TreePageSel(ASel, AStep, ACount: Integer): Integer;
begin
  Result := TreeMoveSel(ASel, AStep, ACount);
end;

function TreeHomeSel(ACount: Integer): Integer;
begin
  Result := 0;
end;

function TreeEndSel(ACount: Integer): Integer;
begin
  if ACount <= 0 then
    Exit(0);
  Result := ACount - 1;
end;

function TreeClampTop(ATop, ATotal, AVisH: Integer): Integer;
begin
  Result := ATop;
  if Result > ATotal - AVisH then
    Result := ATotal - AVisH;
  if Result < 0 then
    Result := 0;
end;

function TreeProjectCount(const ASessions: TTreeSessionArray;
  const AKey: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.High(ASessions) do
    if ASessions[I].ProjectKey = AKey then
      Inc(Result);
end;

function TreeProjectIndex(const ASessions: TTreeSessionArray;
  const AKey: string; APos: Integer): Integer;
var
  I, N: Integer;
begin
  if APos < 0 then
    Exit(-1);
  N := 0;
  for I := 0 to System.High(ASessions) do
    if ASessions[I].ProjectKey = AKey then
    begin
      if N = APos then
        Exit(I);
      Inc(N);
    end;
  Result := -1;
end;

function TreeProjectPos(const ASessions: TTreeSessionArray;
  ASession: Integer): Integer;
var
  I: Integer;
begin
  if (ASession < 0) or (ASession > System.High(ASessions)) then
    Exit(-1);
  Result := 0;
  for I := 0 to ASession - 1 do
    if ASessions[I].ProjectKey = ASessions[ASession].ProjectKey then
      Inc(Result);
end;

function TreeBuildProjects(const ASessions: TTreeSessionArray;
  const ACollapsed: TStringArray): TTreeProjectArray;
var
  I, J, K: Integer;
  LFound, LCollapsed: Boolean;
begin
  Result := nil;
  SetLength(Result, System.Length(ASessions));
  K := 0;
  for I := 0 to System.High(ASessions) do
  begin
    LFound := False;
    for J := 0 to K - 1 do
      if Result[J].Key = ASessions[I].ProjectKey then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
    begin
      Inc(Result[J].Count);
      Continue;
    end;
    LCollapsed := False;
    for J := 0 to System.High(ACollapsed) do
      if ACollapsed[J] = ASessions[I].ProjectKey then
      begin
        LCollapsed := True;
        Break;
      end;
    Result[K].Key := ASessions[I].ProjectKey;
    if ASessions[I].ProjectName <> '' then
      Result[K].ShortName := ASessions[I].ProjectName
    else
      Result[K].ShortName := ASessions[I].ProjectKey;
    Result[K].Count := 1;
    Result[K].Collapsed := LCollapsed;
    Inc(K);
  end;
  SetLength(Result, K);
end;

function TreeRowsTotal(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to System.High(AProjects) do
  begin
    Inc(Result);
    if not AProjects[I].Collapsed then
      Result := Result + TreeProjectCount(ASessions, AProjects[I].Key) *
        kTreeSessionRows;
  end;
end;

function TreeSessionFirstRow(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray; ASession: Integer): Integer;
var
  I, P, R, Pos: Integer;
begin
  Result := -1;
  if (ASession < 0) or (ASession > System.High(ASessions)) then
    Exit;
  P := -1;
  for I := 0 to System.High(AProjects) do
    if AProjects[I].Key = ASessions[ASession].ProjectKey then
    begin
      P := I;
      Break;
    end;
  if (P < 0) or AProjects[P].Collapsed then
    Exit;
  R := 0;
  for I := 0 to P - 1 do
  begin
    Inc(R);
    if not AProjects[I].Collapsed then
      R := R + TreeProjectCount(ASessions, AProjects[I].Key) * kTreeSessionRows;
  end;
  Inc(R); { 项目头行 }
  Pos := 0;
  for I := 0 to ASession - 1 do
    if ASessions[I].ProjectKey = ASessions[ASession].ProjectKey then
      Inc(Pos);
  Result := R + Pos * kTreeSessionRows;
end;

function TreeRowAt(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray; ARow: Integer;
  out AProject, ASession, ASub: Integer): TTreeRowKind;
var
  I, R, N, S: Integer;
begin
  AProject := -1;
  ASession := -1;
  ASub := 0;
  Result := trkProject;
  if ARow < 0 then
    Exit;
  R := 0;
  for I := 0 to System.High(AProjects) do
  begin
    if ARow = R then
    begin
      AProject := I;
      Exit(trkProject);
    end;
    Inc(R);
    if AProjects[I].Collapsed then
      Continue;
    N := TreeProjectCount(ASessions, AProjects[I].Key) * kTreeSessionRows;
    if ARow < R + N then
    begin
      AProject := I;
      S := (ARow - R) div kTreeSessionRows;
      ASub := (ARow - R) mod kTreeSessionRows;
      ASession := TreeProjectIndex(ASessions, AProjects[I].Key, S);
      Result := trkSession;
      Exit;
    end;
    Inc(R, N);
  end;
  AProject := -1;
end;

function TreeFollowTopSession(ACurTop, ASel: Integer;
  const AProjects: TTreeProjectArray; const ASessions: TTreeSessionArray;
  AVisH: Integer): Integer;
var
  LSel, LFirst, LLast, LTotal: Integer;
begin
  LTotal := TreeRowsTotal(AProjects, ASessions);
  if AVisH < 1 then
    AVisH := 1;
  LSel := TreeMoveSel(ASel, 0, System.Length(ASessions));
  LFirst := TreeSessionFirstRow(AProjects, ASessions, LSel);
  if LFirst < 0 then
    Exit(TreeClampTop(ACurTop, LTotal, AVisH));
  LLast := LFirst + kTreeSessionRows - 1;
  Result := ACurTop;
  if LFirst < Result then
    Result := LFirst
  else if LLast >= Result + AVisH then
    Result := LLast - AVisH + 1;
  Result := TreeClampTop(Result, LTotal, AVisH);
end;

function TreeFindId(const A: TTreeSessionArray; const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to System.High(A) do
    if A[I].Id = AId then
      Exit(I);
  Result := -1;
end;

function TreeCarrySel(const A: TTreeSessionArray; ASel: Integer;
  const APrevId: string): Integer;
var
  LIdx: Integer;
begin
  LIdx := TreeFindId(A, APrevId);
  if LIdx >= 0 then
    Exit(LIdx);
  Result := TreeMoveSel(ASel, 0, System.Length(A));
end;

{ 指针 → 命中面。行归属复用 TreeRowAt（行号空间单源），槽位列与
  '[+]' 右端按渲染同一算式复算（内容右界 = 带宽-1，可滚时让 1 列给
  滚动条）。抓取带比槽位宽 1 列（锚 grok scrollbar_grab_zone：滑块
  轨 ±1 列容错，避免贴边难点）。 }
function TreeHitTest(const AProjects: TTreeProjectArray;
  const ASessions: TTreeSessionArray; ATop, AVisH, ALocalX, ALocalY,
  ALocalW: Integer; AScrollable: Boolean): TTreeHit;
var
  LRight, LRow, LProj, LSess, LSub: Integer;
  LKind: TTreeRowKind;
begin
  Result := Default(TTreeHit);
  Result.Project := -1;
  Result.Session := -1;
  if (AVisH < 1) or (ALocalW < 1) or (ALocalX < 0) or (ALocalX >= ALocalW)
    or (ALocalY < 0) then
    Exit;
  Result.Y := ALocalY;
  LRight := ALocalW - 1;
  if AScrollable then
    Dec(LRight);   { 末列让给滚动条槽（与渲染同一判据） }
  { 工具栏行：右端 3 格 = '[+]'（y=0 与内容行不重叠，优先判也无歧义） }
  if ALocalY = 0 then
  begin
    if (ALocalX >= LRight - kTreeNewBtnW + 1) and (ALocalX <= LRight) then
      Result.Kind := thkNew;
    Exit;
  end;
  { 搜索框行 = 聚焦命中面；其余 chrome 空行无动作（诚实不假装可输入） }
  if ALocalY < kTreeChromeRows then
  begin
    if ALocalY = kTreeSearchRowY then
      Result.Kind := thkSearch;
    Exit;
  end;
  LRow := ALocalY - kTreeChromeRows;
  if LRow >= AVisH then
    Exit;
  { 滚动条抓取带：槽位列 + 左邻 1 列容错 }
  if AScrollable and (ALocalX >= LRight) then
  begin
    Result.Kind := thkScrollTrack;
    Exit;
  end;
  LKind := TreeRowAt(AProjects, ASessions, ATop + LRow, LProj, LSess, LSub);
  if LProj < 0 then
    Exit;
  Result.Project := LProj;
  if LKind = trkProject then
  begin
    Result.Kind := thkProject;
    Exit;
  end;
  if (LSess < 0) or (LSess > System.High(ASessions)) then
  begin
    Result.Project := -1;
    Exit;
  end;
  Result.Kind := thkSession;
  Result.Session := LSess;
  Result.Sub := LSub;
end;

function TreeHitEq(const A, B: TTreeHit): Boolean;
begin
  Result := (A.Kind = B.Kind) and (A.Project = B.Project) and
    (A.Session = B.Session);
end;

function TreeWheelLines(ALines, AVisH: Integer): Integer;
begin
  { 步长封顶到半个视口（grok list_pane：小视口不一步跨过整屏），
    下限 1 行——AVisH=1 时半屏为 0，仍保 1 行可动。 }
  Result := ALines;
  if Result > AVisH div 2 then
    Result := AVisH div 2;
  if Result < 1 then
    Result := 1;
end;

end.
