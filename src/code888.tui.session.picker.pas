unit code888.tui.session.picker;

{**
 * picker 分组纯函数（session 剥离）。
 * 日期→天数→相对分组均为纯整数换算；const 参数零拷贝，无资源持有。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.text.utf8,   { 退格按码点 }
  code888.session.core,
  code888.tui.app;

type
  { picker 过滤后下标映射（指向元数组；与会话 FRecentFiltered 同构，
    值语义整体赋回）。 }
  TSessionPickerIndexArray = array of Integer;
  { picker 提交前检决策（PreparePickerSubmit 单源；facet 纯决策零副作用）。
    psoReject = 越界/空值温和拒；psoIdempotent = 同值幂等（调用方关子模态，
    零回调）；psoOk = 可调回调。 }
  TSessionPickerSubmitOp = (psoReject, psoIdempotent, psoOk);
  { S24/S26/K62 picker 数据装配（值语义；loop 只读镜像 + 纯交互态）。
    Metas = 会话元镜像；Filtered = 过滤后下标映射；LowerIds/LowerTitles =
    小写列缓存（与 Metas 等长）；ScrollTop = 滚动视口顶；NowIso = 分组
    基准注入（'' = 实现内现取 core time）；DeleteArmSel/DeleteFailHint =
    两段式删除武装与失败瞬态；PreviewId/PreviewLines = transcript 预览
    缓存。回调钩子仍由会话持有，不入装配。 }
  TSessionPickerData = record
    Metas: TSessionMetaArray;
    Filtered: TSessionPickerIndexArray;
    LowerIds: TStringArray;
    LowerTitles: TStringArray;
    ScrollTop: Integer;
    NowIso: string;
    DeleteArmSel: Integer;
    DeleteFailHint: Boolean;
    PreviewId: string;
    PreviewLines: TStringArray;
    { P2-166 名册当前会话 Id（行首 ● 标记；空 = 不标记，/resume 保持空）。 }
    CurrentId: string;
  end;

{ picker 数据装配初值（滚动顶 0；武装 -1；其余空）。 }
procedure SessionPickerDataInit(var AData: TSessionPickerData);

{ 'YYYY-MM-DD' → civil 天数；坏串 → 0。 }
function TuiPickerDayNum(const ADatePart: string): Int64;
{ 相对 now 的日差分组：0=today / 1=yesterday / 2=this week / 3=older。 }
function TuiPickerGroupOf(const ANowIso, AUpdatedAt: string): Integer;
{ S26 picker 行命中判定（小写列匹配；空过滤全中；const 参数零拷贝）。 }
function TuiPickerRowMatches(const ALowerId, ALowerTitle, AFilterLower: string): Boolean;
{ S26 过滤映射纯构造（空过滤全量直填；非空按小写列命中；const 零拷贝，
  无资源持有；调用方整体赋回并钳制选中）。 }
function TuiPickerFilteredIndices(const ALowerIds, ALowerTitles: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
const
  { S24 picker 视口行数（滚动跟随窗高；与 EnsureVisible/渲染窗同源）。 }
  kPickerViewRows = 10;
{ S24 显示行模型纯累加（每组先占一行组头，条目随后；ASelRow = 选中条目
  显示行号；const 零拷贝，调用方备好分组序列）。 }
procedure TuiPickerDisplayModel(const AGroups: array of Integer; ASel: Integer;
  out ATotal, ASelRow: Integer);
{ S24 视口滚动跟随纯函数（选中显示行出窗即平移；越界收敛；调用方整体赋回）。 }
function TuiPickerFollowTop(ACurTop, ATotal, ASelRow: Integer): Integer;
{ S26 小写列缓存纯构造（与元数组等长；const 零拷贝；调用方整体赋回）。 }
procedure TuiPickerBuildLower(const AMetas: TSessionMetaArray;
  out ALowerIds, ALowerTitles: TStringArray);
{ S24 子模态目标纯挑选（选中越界/无回调能力 → -1；const 零拷贝）。 }
function TuiPickerSubmodalTarget(ASel: Integer;
  const AFiltered: array of Integer; AHasCallback: Boolean): Integer;
{ K84/K93 提交前检纯决策（越界守卫/空值温和拒/同值幂等；const 零拷贝）。 }
function TuiPickerSubmitOp(AMove, AMode: Boolean; ATarget, AMetasN: Integer;
  const ACur, ANew: string): TSessionPickerSubmitOp;
{ K62/K93 镜像摘除（元下标处删除 + 小写列同步；调用方已守卫下标合法；
  var 整体落账；等长失步时置 ANeedRebuild，调用方调 BuildLower 自愈）。 }
procedure TuiPickerDeleteShift(var AMetas: TSessionMetaArray;
  var ALowerIds, ALowerTitles: TStringArray; AMetaIdx: Integer;
  out ANeedRebuild: Boolean);
{ K84 重命名落账（标题换装 + 小写列同步；var 整体落账；失步置 ANeedRebuild）。 }
procedure TuiPickerRenameTitle(var AMetas: TSessionMetaArray;
  var ALowerTitles: TStringArray; AMetaIdx: Integer; const ANew: string;
  out ANeedRebuild: Boolean);
{ 选择器标题五态纯函数（重命名/迁移/武装确认/失败瞬态/常规；const 零拷贝；
  调用方按盒宽截断；语义与旧内联分支逐字节一致）。 }
function TuiPickerTitleText(const AMetas: TSessionMetaArray;
  const AFiltered: TSessionPickerIndexArray; ARenameMode: Boolean;
  ARenameTarget: Integer; ARenameFail: Boolean; const ARenameId,
  ARenameContent: string; AMoveMode: Boolean; AMoveTarget: Integer;
  AMoveFail: Boolean; const AMoveId, AMoveContent: string;
  AMoveWithChanges: Boolean; ADeleteArmSel: Integer; ADeleteFailHint: Boolean;
  const AFilter: string; ASel: Integer): string;
{ 组头标签纯映射（0 today / 1 yesterday / 2 this week / else older）。 }
function TuiPickerGroupLabel(AGroup: Integer): string;
{ 条目右侧元文本纯函数（计数· + 时间片；组0取12位5字符 else 取6位5字符；
  与旧内联分支逐字节一致）。 }
function TuiPickerMetaText(const AUpdatedAt: string; AMsgCount,
  AGroup: Integer): string;
{ 条目显示标题纯函数（空标题回落 Id；const 零拷贝）。 }
function TuiPickerDisplayTitle(const AMetaTitle, AMetaId: string): string;
{ 窗口顶钳制纯函数（越界收敛；调用方整体赋回）。 }
function TuiPickerClampTop(ACurTop, ATotal, AVisRows: Integer): Integer;
{ 会话 picker 执行器（ApplyEvent picker 键路持锁执行面；纯状态，零 effect；
  过滤重建/预览刷新留调用方——与旧内联逐字节一致）。
  FilterAppend/Backspace = 过滤串改字（空格保留；空串删尾 no-op，
  关闭判定留调用方 S26 空串关 picker 语义）；
  Home = 选中首 + 回顶 + 解除武装；End = 选中尾 + 解除武装
  （预览刷新/可见性收敛留调用方）。 }
procedure SessionPickerFilterAppend(var AFilter: string; const ACh: string);
procedure SessionPickerFilterBackspace(var AFilter: string);
procedure SessionPickerHome(var ARecent: TTuiRecentState;
  var AData: TSessionPickerData);
procedure SessionPickerEnd(var ARecent: TTuiRecentState;
  var AData: TSessionPickerData);
{ 删除武装解除（移动选中时清武装 + 清瞬态失败提示；pkoUp/pkoDown 共用）。 }
procedure SessionPickerDisarm(var AData: TSessionPickerData);
{ picker 盒高纯函数（标题 1 + 可见行；预览行 + 分隔 1，上限区高 -2；
  与 RenderRecentPicker 旧内联逐字节一致）。 }
function SessionPickerBoxH(APreviewN, AScrollH: Integer): Integer;
{ 子模态目标 Id 安全读取（越界回空串；重命名/迁移标题参数共用）。 }
function SessionPickerTargetId(const AMetas: TSessionMetaArray;
  ATarget: Integer): string;
{ picker 标题行整装（五态标题；目标 Id 安全读取内聚其中；
  截断留调用方 ClipToWidth 单点——ClipToWidth 居 view，picker 反引成环；
  与 RenderRecentPicker 旧内联 TitleText/TargetId 两段逐字节一致）。 }
function SessionPickerTitleRow(const AMetas: TSessionMetaArray;
  const AFiltered: TSessionPickerIndexArray; ARenameMode: Boolean;
  ARenameTarget: Integer; ARenameFail: Boolean; const ARenameId: string;
  const AEditorText: string; AMoveMode: Boolean; AMoveTarget: Integer;
  AMoveFail: Boolean; const AMoveId: string; AMoveWithChanges: Boolean;
  ADeleteArmSel: Integer; ADeleteFailHint: Boolean; const AFilter: string;
  ASel: Integer): string;

const
  { T5 收尾文件 picker 可视行数 = 6（grok 三套补全下拉 MAX_VISIBLE_ROWS=6 同口径，
    与 nodemodal.GlobalSearchVisible 默认 6 行同值；补全面板 PICKER_COMPLETE_MAX=10
    是补全形态，不复用）。 }
  kFilePickerVisRows = 6;

{ T5 收尾全局文件 picker 纯面（复用会话 picker，不复制）。
  过滤判据复用 TuiPickerRowMatches（文件无标题列，标题传 ''；不用
  TuiPickerFilteredIndices 双数组版——其按 ALowerTitles[LI] 取下标，
  空标题数组会越界）；分组单组全 0（display 经 TuiPickerDisplayModel
  传全 0 组数组复用）；行标题 = 全路径（TuiPickerDisplayTitle 空标题
  回落）；行 meta = 目录前缀（core.fs.path 纯串，零 IO）；预览由调用方
  经 core.fs 读入后调 view.picker.SessionViewPickerPreviewRows 既有绘制
  （本纯面不做 IO，本刀只锁过滤/分组/行文本）。 }
function TuiFilePickerFilteredIndices(const ALowerFiles: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
{ 单组分组序列纯构造（全 0；与 Filtered 等长；调用方整体赋回后调
  TuiPickerDisplayModel 复用显示行模型）。 }
function TuiFilePickerGroups(ACount: Integer): TSessionPickerIndexArray;
{ 文件行 meta 纯串（目录前缀；bare 文件名回 ''；core.fs.path FsPathDir
  纯串，'.' 回落 ''）。 }
function TuiFilePickerMetaText(const APath: string): string;
{ G21 文件小写列缓存纯构造（与元数组等长；const 零拷贝；调用方整体赋回后调
  TuiFilePickerFilteredIndices；与 TuiPickerBuildLower 同契约，不复制判据）。 }
function TuiFilePickerBuildLowerFiles(const AFiles: array of string): TStringArray;
{ G21 文件预览行数上限纯函数（缺省 6 行对齐 grok MAX_VISIBLE_ROWS；
  调用方经 core.fs 读入后截断至此数再调 view.picker 既有绘制）。 }
function TuiFilePickerPreviewCap(ATotal: Integer): Integer;
{ G22 最小 roster 纯面（复用会话 picker，不复制；数据源走快照口 ListRecent
  调用方注入，零 I/O；跨会话写不做，提交走 efResumeSession 窄口；装配见
  ROADMAP P2-166）。 }
function TuiRosterFilteredIndices(const ALowerIds: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
{ 平坦名册分组序列纯构造（全 -1：显示模型以 -1 为首值哨兵，故不着组头行；
  与 Filtered 等长；经 TuiPickerDisplayModel 复用）。 }
function TuiRosterGroups(ACount: Integer): TSessionPickerIndexArray;
{ 名册标题行纯串（固定形 ' roster [N] '；有过滤串时追加 filter=<f>，
  截断留调用方单点）。 }
function TuiRosterTitle(ACount: Integer; const AFilter: string = ''): string;
{ 名册空态文案纯串（无过滤串 = 尚未有会话；有过滤串 = 无命中）。 }
function TuiRosterEmptyText(AMetaCount: Integer;
  const AFilter: string): string;
{ 名册预览行数上限（kFilePickerVisRows 同口径 6，不另起常量）。 }
function TuiRosterPreviewCap(ATotal: Integer): Integer;
{ G22 compact/minimal 显示密度（in-place 切换，去边距，语义零变；
  0 值 wdComfortable 即既有视觉，默认关→显式开；只产数字，不碰渲染面）。 }
type
  TWorkbenchDensity = (wdComfortable, wdCompact, wdMinimal);
{ chrome 高（Comfortable=6 与 kModalChromeH 同值；Compact=4；Minimal=2）。 }
function WorkbenchDensityChrome(ADensity: TWorkbenchDensity): Integer;
{ 边距（Comfortable=1；Compact/Minimal=0 去边距）。 }
function WorkbenchDensityPad(ADensity: TWorkbenchDensity): Integer;
{ 内容宽（盒宽 − 2×边距；Comfortable 另 −2 边框，NeedScroll 再 −1 还槽位，
  与 ModalGeom.ContentW 同式；Compact/Minimal 去边框，边距即内容缩进）。 }
function WorkbenchDensityInnerW(ABoxW: Integer; ADensity: TWorkbenchDensity;
  ANeedScroll: Boolean = False): Integer;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.fs.path;

function TuiPickerDayNum(const ADatePart: string): Int64;
var
  Y, M, D, Era, Yoe, DoY, DoE: Int64;

  function NumAt(AFrom, ALen: Integer): Int64;
  var
    I: Integer;
  begin
    Result := 0;
    for I := AFrom to AFrom + ALen - 1 do
    begin
      if (I > Length(ADatePart)) or (ADatePart[I] < '0') or
        (ADatePart[I] > '9') then
        Exit(-1);
      Result := Result * 10 + (Ord(ADatePart[I]) - Ord('0'));
    end;
  end;

begin
  Result := 0;
  if Length(ADatePart) < 10 then
    Exit;
  Y := NumAt(1, 4);
  M := NumAt(6, 2);
  D := NumAt(9, 2);
  if (Y < 1) or (M < 1) or (M > 12) or (D < 1) or (D > 31) then
    Exit;
  if M <= 2 then
  begin
    Dec(Y);
    Inc(M, 12);
  end;
  Era := Y div 400;
  Yoe := Y - Era * 400;
  DoY := (153 * M + 2) div 5 + D - 1;
  DoE := Yoe * 365 + Yoe div 4 - Yoe div 100 + DoY;
  Result := Era * 146097 + DoE - 719468;
end;

function TuiPickerGroupOf(const ANowIso, AUpdatedAt: string): Integer;
var
  LDiff: Int64;
begin
  LDiff := TuiPickerDayNum(Copy(ANowIso, 1, 10)) -
    TuiPickerDayNum(Copy(AUpdatedAt, 1, 10));
  if TuiPickerDayNum(Copy(AUpdatedAt, 1, 10)) = 0 then
    Exit(3);
  if LDiff <= 0 then
    Result := 0
  else if LDiff = 1 then
    Result := 1
  else if LDiff <= 6 then
    Result := 2
  else
    Result := 3;
end;

function TuiPickerRowMatches(const ALowerId, ALowerTitle, AFilterLower: string): Boolean;
begin
  if AFilterLower = '' then
    Exit(True);
  if Pos(AFilterLower, ALowerId) > 0 then
    Exit(True);
  if (ALowerTitle <> '') and (Pos(AFilterLower, ALowerTitle) > 0) then
    Exit(True);
  Result := False;
end;

function TuiPickerFilteredIndices(const ALowerIds, ALowerTitles: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
var
  LI, LN: Integer;
begin
  Result := nil;
  if AFilterLower = '' then
  begin
    { 空过滤全量直填（单次分配）。 }
    System.SetLength(Result, System.Length(ALowerIds));
    for LI := 0 to System.Length(ALowerIds) - 1 do
      Result[LI] := LI;
    Exit;
  end;
  { 非空按小写列命中（确切长度两次遍历；会话列表小规模，零复用分配可接受）。 }
  LN := 0;
  for LI := 0 to System.Length(ALowerIds) - 1 do
    if TuiPickerRowMatches(ALowerIds[LI], ALowerTitles[LI], AFilterLower) then
      Inc(LN);
  System.SetLength(Result, LN);
  LN := 0;
  for LI := 0 to System.Length(ALowerIds) - 1 do
    if TuiPickerRowMatches(ALowerIds[LI], ALowerTitles[LI], AFilterLower) then
    begin
      Result[LN] := LI;
      Inc(LN);
    end;
end;

procedure TuiPickerDisplayModel(const AGroups: array of Integer; ASel: Integer;
  out ATotal, ASelRow: Integer);
var
  LI, LPg: Integer;
begin
  ATotal := 0;
  ASelRow := 0;
  LPg := -1;
  for LI := 0 to System.Length(AGroups) - 1 do
  begin
    if AGroups[LI] <> LPg then
    begin
      Inc(ATotal);   { 组头行 }
      LPg := AGroups[LI];
    end;
    if LI = ASel then
      ASelRow := ATotal;
    Inc(ATotal);
  end;
end;

function TuiPickerFollowTop(ACurTop, ATotal, ASelRow: Integer): Integer;
begin
  Result := ACurTop;
  if ASelRow < Result then
    Result := ASelRow;
  if ASelRow >= Result + kPickerViewRows then
    Result := ASelRow - (kPickerViewRows - 1);
  if Result > ATotal - kPickerViewRows then
    Result := ATotal - kPickerViewRows;
  if Result < 0 then
    Result := 0;
end;

procedure TuiPickerBuildLower(const AMetas: TSessionMetaArray;
  out ALowerIds, ALowerTitles: TStringArray);
var
  LI: Integer;
begin
  ALowerIds := nil;
  ALowerTitles := nil;
  System.SetLength(ALowerIds, System.Length(AMetas));
  System.SetLength(ALowerTitles, System.Length(AMetas));
  for LI := 0 to System.Length(AMetas) - 1 do
  begin
    ALowerIds[LI] := LowerCase(AMetas[LI].Id);
    ALowerTitles[LI] := LowerCase(AMetas[LI].Title);
  end;
end;

function TuiPickerSubmodalTarget(ASel: Integer;
  const AFiltered: array of Integer; AHasCallback: Boolean): Integer;
begin
  if not AHasCallback then
    Exit(-1);
  if (ASel < 0) or (ASel >= System.Length(AFiltered)) then
    Exit(-1);
  Result := AFiltered[ASel];
end;

function TuiPickerSubmitOp(AMove, AMode: Boolean; ATarget, AMetasN: Integer;
  const ACur, ANew: string): TSessionPickerSubmitOp;
begin
  if (not AMode) or (ATarget < 0) or (ATarget >= AMetasN) then
    Exit(psoReject);
  if AMove then
  begin
    if ANew = ACur then
      Exit(psoIdempotent);
    if ANew = '' then
      Exit(psoReject);
  end
  else
  begin
    if ANew = '' then
      Exit(psoReject);
    if ANew = ACur then
      Exit(psoIdempotent);
  end;
  Result := psoOk;
end;

procedure TuiPickerDeleteShift(var AMetas: TSessionMetaArray;
  var ALowerIds, ALowerTitles: TStringArray; AMetaIdx: Integer;
  out ANeedRebuild: Boolean);
var
  LI: Integer;
begin
  ANeedRebuild := False;
  for LI := AMetaIdx to System.Length(AMetas) - 2 do
  begin
    AMetas[LI] := AMetas[LI + 1];
    if (LI >= 0) and (LI + 1 < System.Length(ALowerIds)) then
    begin
      ALowerIds[LI] := ALowerIds[LI + 1];
      ALowerTitles[LI] := ALowerTitles[LI + 1];
    end;
  end;
  System.SetLength(AMetas, System.Length(AMetas) - 1);
  if System.Length(ALowerIds) = System.Length(AMetas) + 1 then
  begin
    System.SetLength(ALowerIds, System.Length(AMetas));
    System.SetLength(ALowerTitles, System.Length(AMetas));
  end
  else
    ANeedRebuild := True;
end;

procedure TuiPickerRenameTitle(var AMetas: TSessionMetaArray;
  var ALowerTitles: TStringArray; AMetaIdx: Integer; const ANew: string;
  out ANeedRebuild: Boolean);
begin
  ANeedRebuild := False;
  AMetas[AMetaIdx].Title := ANew;
  if (AMetaIdx >= 0) and (AMetaIdx < System.Length(ALowerTitles)) then
    ALowerTitles[AMetaIdx] := LowerCase(ANew)
  else
    ANeedRebuild := True;
end;

procedure SessionPickerDataInit(var AData: TSessionPickerData);
begin
  AData.Metas := nil;
  AData.Filtered := nil;
  AData.LowerIds := nil;
  AData.LowerTitles := nil;
  AData.ScrollTop := 0;
  AData.NowIso := '';
  AData.DeleteArmSel := -1;
  AData.DeleteFailHint := False;
  AData.PreviewId := '';
  AData.PreviewLines := nil;
end;

function TuiPickerTitleText(const AMetas: TSessionMetaArray;
  const AFiltered: TSessionPickerIndexArray; ARenameMode: Boolean;
  ARenameTarget: Integer; ARenameFail: Boolean; const ARenameId,
  ARenameContent: string; AMoveMode: Boolean; AMoveTarget: Integer;
  AMoveFail: Boolean; const AMoveId, AMoveContent: string;
  AMoveWithChanges: Boolean; ADeleteArmSel: Integer; ADeleteFailHint: Boolean;
  const AFilter: string; ASel: Integer): string;
begin
  if ARenameMode and (ARenameTarget >= 0) and
    (ARenameTarget < System.Length(AMetas)) then
  begin
    if ARenameFail then
      Result := ' rename failed '
    else
      Result := ' rename ';
    Result := Result + ARenameId + ': ' + ARenameContent + '_';
    Exit;
  end;
  if AMoveMode and (AMoveTarget >= 0) and
    (AMoveTarget < System.Length(AMetas)) then
  begin
    if AMoveFail then
      Result := ' move failed '
    else
      Result := ' move to dir ';
    Result := Result + AMoveId + ': ' + AMoveContent + '_';
    if AMoveWithChanges then
      Result := Result + ' [x]changes(ctrl+t)';
    Exit;
  end;
  if (ADeleteArmSel >= 0) and (ADeleteArmSel < System.Length(AFiltered)) then
  begin
    Result := ' delete ' +
      AMetas[AFiltered[ADeleteArmSel]].Id + '? ctrl+d again ';
    Exit;
  end;
  if ADeleteFailHint then
    Exit(' delete failed ');
  if System.Length(AFiltered) > 0 then
    Result := ' sessions [filter=' + AFilter + '] ' +
      IntToStr(ASel + 1) + '/' + IntToStr(System.Length(AFiltered)) + ' '
  else
    Result := ' sessions [filter=' + AFilter + '] no match ';
end;

function TuiPickerGroupLabel(AGroup: Integer): string;
begin
  case AGroup of
    0: Result := ' today';
    1: Result := ' yesterday';
    2: Result := ' this week';
  else
    Result := ' older';
  end;
end;

function TuiPickerMetaText(const AUpdatedAt: string; AMsgCount,
  AGroup: Integer): string;
begin
  Result := IntToStr(AMsgCount) + '·';
  if AGroup = 0 then
    Result := Result + System.Copy(AUpdatedAt, 12, 5)
  else
    Result := Result + System.Copy(AUpdatedAt, 6, 5);
end;

function TuiPickerDisplayTitle(const AMetaTitle, AMetaId: string): string;
begin
  if AMetaTitle = '' then
    Result := AMetaId
  else
    Result := AMetaTitle;
end;

function TuiPickerClampTop(ACurTop, ATotal, AVisRows: Integer): Integer;
begin
  Result := ACurTop;
  if Result > ATotal - AVisRows then
    Result := ATotal - AVisRows;
  if Result < 0 then
    Result := 0;
end;

procedure SessionPickerFilterAppend(var AFilter: string; const ACh: string);
begin
  AFilter := AFilter + ACh;
end;

procedure SessionPickerFilterBackspace(var AFilter: string);
begin
  if AFilter <> '' then
    { 审查批次1 medium：按码点退格（追加侧是 UTF8 原样）——
    旧实现按字节删尾，输入中文后过滤串非法 UTF-8：标题行显示坏字节，
    `TuiPickerRowMatches` 的 Pos 永远不中（表现为「无匹配」，只能 Esc 清空）。 }
  AFilter := UTF8TrimLastChar(AFilter);
end;

procedure SessionPickerHome(var ARecent: TTuiRecentState;
  var AData: TSessionPickerData);
begin
  AData.DeleteArmSel := -1;
  ARecent.Sel := 0;
  AData.ScrollTop := 0;
end;

procedure SessionPickerEnd(var ARecent: TTuiRecentState;
  var AData: TSessionPickerData);
begin
  AData.DeleteArmSel := -1;
  ARecent.Sel := System.Length(AData.Filtered) - 1;
end;

{ 删除武装解除（移动选中时清武装 + 清瞬态失败提示；pkoUp/pkoDown 共用）。 }
procedure SessionPickerDisarm(var AData: TSessionPickerData);
begin
  AData.DeleteArmSel := -1;
  AData.DeleteFailHint := False;
end;

function SessionPickerBoxH(APreviewN, AScrollH: Integer): Integer;
begin
  Result := 1 + kPickerViewRows;
  if APreviewN > 0 then
  begin
    Result := Result + APreviewN + 1;
    if Result > AScrollH - 2 then
      Result := AScrollH - 2;
  end;
end;

function SessionPickerTargetId(const AMetas: TSessionMetaArray;
  ATarget: Integer): string;
begin
  Result := '';
  if (ATarget >= 0) and (ATarget < System.Length(AMetas)) then
    Result := AMetas[ATarget].Id;
end;

function SessionPickerTitleRow(const AMetas: TSessionMetaArray;
  const AFiltered: TSessionPickerIndexArray; ARenameMode: Boolean;
  ARenameTarget: Integer; ARenameFail: Boolean; const ARenameId: string;
  const AEditorText: string; AMoveMode: Boolean; AMoveTarget: Integer;
  AMoveFail: Boolean; const AMoveId: string; AMoveWithChanges: Boolean;
  ADeleteArmSel: Integer; ADeleteFailHint: Boolean; const AFilter: string;
  ASel: Integer): string;
begin
  Result := TuiPickerTitleText(AMetas, AFiltered,
    ARenameMode, ARenameTarget, ARenameFail, ARenameId, AEditorText,
    AMoveMode, AMoveTarget, AMoveFail, AMoveId, AEditorText,
    AMoveWithChanges, ADeleteArmSel, ADeleteFailHint, AFilter, ASel);
end;

function TuiFilePickerFilteredIndices(const ALowerFiles: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
var
  LI, LN: Integer;
begin
  Result := nil;
  if AFilterLower = '' then
  begin
    System.SetLength(Result, System.Length(ALowerFiles));
    for LI := 0 to System.Length(ALowerFiles) - 1 do
      Result[LI] := LI;
    Exit;
  end;
  LN := 0;
  for LI := 0 to System.Length(ALowerFiles) - 1 do
    if TuiPickerRowMatches(ALowerFiles[LI], '', AFilterLower) then
      Inc(LN);
  System.SetLength(Result, LN);
  LN := 0;
  for LI := 0 to System.Length(ALowerFiles) - 1 do
    if TuiPickerRowMatches(ALowerFiles[LI], '', AFilterLower) then
    begin
      Result[LN] := LI;
      Inc(LN);
    end;
end;

function TuiFilePickerGroups(ACount: Integer): TSessionPickerIndexArray;
var
  LI: Integer;
begin
  Result := nil;
  if ACount <= 0 then
    Exit;
  System.SetLength(Result, ACount);
  for LI := 0 to ACount - 1 do
    Result[LI] := 0;
end;

function TuiFilePickerMetaText(const APath: string): string;
begin
  Result := '';
  if APath = '' then
    Exit;
  Result := FsPathDir(APath);
  if Result = '.' then
    Result := '';
end;

function TuiFilePickerBuildLowerFiles(const AFiles: array of string): TStringArray;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(AFiles));
  for LI := 0 to System.Length(AFiles) - 1 do
    Result[LI] := LowerCase(AFiles[LI]);
end;

function TuiFilePickerPreviewCap(ATotal: Integer): Integer;
begin
  Result := ATotal;
  if Result < 0 then
    Result := 0;
  if Result > kFilePickerVisRows then
    Result := kFilePickerVisRows;
end;

function TuiRosterFilteredIndices(const ALowerIds: array of string;
  const AFilterLower: string): TSessionPickerIndexArray;
var
  LI, LN: Integer;
begin
  Result := nil;
  if AFilterLower = '' then
  begin
    System.SetLength(Result, System.Length(ALowerIds));
    for LI := 0 to System.Length(ALowerIds) - 1 do
      Result[LI] := LI;
    Exit;
  end;
  LN := 0;
  for LI := 0 to System.Length(ALowerIds) - 1 do
    if TuiPickerRowMatches(ALowerIds[LI], '', AFilterLower) then
      Inc(LN);
  System.SetLength(Result, LN);
  LN := 0;
  for LI := 0 to System.Length(ALowerIds) - 1 do
    if TuiPickerRowMatches(ALowerIds[LI], '', AFilterLower) then
    begin
      Result[LN] := LI;
      Inc(LN);
    end;
end;

function TuiRosterGroups(ACount: Integer): TSessionPickerIndexArray;
var
  LI: Integer;
begin
  Result := nil;
  if ACount <= 0 then
    Exit;
  System.SetLength(Result, ACount);
  for LI := 0 to ACount - 1 do
    Result[LI] := -1;
end;

function TuiRosterTitle(ACount: Integer; const AFilter: string): string;
begin
  Result := ' roster [' + IntToStr(ACount) + '] ';
  if AFilter <> '' then
    Result := ' roster [' + IntToStr(ACount) + '] filter=' + AFilter + ' ';
end;

function TuiRosterEmptyText(AMetaCount: Integer;
  const AFilter: string): string;
begin
  if (AFilter <> '') or (AMetaCount > 0) then
    Result := '(no matches)'
  else
    Result := '(no sessions yet)';
end;

function TuiRosterPreviewCap(ATotal: Integer): Integer;
begin
  Result := ATotal;
  if Result < 0 then
    Result := 0;
  if Result > kFilePickerVisRows then
    Result := kFilePickerVisRows;
end;

function WorkbenchDensityChrome(ADensity: TWorkbenchDensity): Integer;
begin
  case ADensity of
    wdCompact: Result := 4;
    wdMinimal: Result := 2;
  else
    Result := 6;
  end;
end;

function WorkbenchDensityPad(ADensity: TWorkbenchDensity): Integer;
begin
  if ADensity = wdComfortable then
    Result := 1
  else
    Result := 0;
end;

function WorkbenchDensityInnerW(ABoxW: Integer; ADensity: TWorkbenchDensity;
  ANeedScroll: Boolean): Integer;
begin
  Result := ABoxW - 2 * WorkbenchDensityPad(ADensity);
  if ADensity = wdComfortable then
    Dec(Result, 2);
  if ANeedScroll then
    Dec(Result);
end;

end.