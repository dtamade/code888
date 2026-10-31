{ S45d —— `/resume` 会话抽屉编排（组合面，session.picker 的持有者）。
  归属：从 `code888.tui.session` 搬出的**抽屉整块**——条目镜像、过滤映射、
  视口跟随、两段式删除、跨根迁移与行内重命名两个子模态、transcript 预览
  缓存，以及整列渲染。

  持有什么：picker 数据（Metas/Filtered/LowerIds/LowerTitles/ScrollTop/
    NowIso/删除武装/预览缓存）+ rename 与 move 两个子模态的六件（模式/
    编辑器/目标/失败提示/随迁变更）+ 三个窄口回调（删除/重命名/迁移，loop
    注入桥实现）。
  不持有什么：抽屉开合、过滤串、选中（都在 reducer `FState.Recent`）；
    会话 Home（预览按调用参数传入，loop 换绑时可能晚于本单元构造）；
    复制 hint 通道（收尾一条瞬态提示走注入的窄口，落地在会话的 clipboard 面）。

  纯度：决策单源在 `code888.tui.session.picker`（日差分组/过滤映射/显示
  行模型/视口跟随/子模态目标/提交前检/镜像落账/摘除）——本单元只执行；
  整列渲染单源在 `code888.tui.session.view.picker`（RecentPickerRender 纯编排）。
  唯一 I/O 是 transcript 预览的 `LoadSessionById`（摘要有行必看，异常
  fail-soft 成空预览，与原实现同姿态）。
}
unit code888.tui.session.pickerctl;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor,
  code888.session,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.session.picker,
  code888.tui.session.view.picker,
  code888.tui.session.view.review;

type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  { 会话 reducer 状态的借用指针（不转移所有权，生命周期 = TuiSession） }
  PTuiState = ^TTuiState;

  { 刀 62：picker 两段式删除回调——True=已删（UI 摘除条目），False=失败
    （瞬态提示）。loop 注入桥实现；桥侧守卫绑定中会话与 busy }
  TDeleteSessionFn = function(const AId: string): Boolean of object;

  { K84：picker 重命名提交回调——True=成功（UI 更新条目题），False=失败
    （瞬态提示、保持输入态可重试）。loop 注入桥实现；守卫同 delete }
  TPickerRenameFn = function(const ASessionId, ANewTitle: string): Boolean of object;

  { K93：picker 跨根迁移回调——收 (Id, WorkspaceKey, DstRoot) 三元组；
    True=成功（行移出本桶列表），False=失败（瞬态提示、保持输入态可重试）。
    路径规整归桥层单点。K100 三态化：smoMovedSourceDirty=迁移已成立但源
    清理失败——同样移出行 + 状态行瞬态提示如实告知残留 }
  TPickerMoveFn = function(const ASessionId, AWorkspaceKey,
    ADstRoot: string; AWithChanges: Boolean): TSessionMoveOutcome of object;

  { 迁移「源清理失败」的瞬态提示通道（落地在会话的 clipboard 面，
    本单元不持复制状态） }
  TSetCopyHintFn = procedure(const AText: string) of object;

  TPickerCtl = class
  public
    { AState = 会话 reducer 状态（只读借用）；ATheme = 渲染配色（借用）；
      ASetCopyHint = 瞬态提示窄口。均不转移所有权。 }
    constructor Create(AState: PTuiState; const ATheme: TTuiTheme;
      ASetCopyHint: TSetCopyHintFn);
    { P2-165 热切换：渲染配色换装（Rename/Move 共用编辑器的文本样式同步）。 }
    procedure SetTheme(const ATheme: TTuiTheme);
    destructor Destroy; override;

    { 三个桥回调注入（loop 经 TuiSession 的 OnPicker* 属性写入） }
    procedure SetDeleteFn(AFn: TDeleteSessionFn);
    procedure SetRenameFn(AFn: TPickerRenameFn);
    procedure SetMoveFn(AFn: TPickerMoveFn);
    { 回调回读（TuiSession 的 OnPicker* 属性读侧） }
    function DeleteFn: TDeleteSessionFn;
    function RenameFn: TPickerRenameFn;
    function MoveFn: TPickerMoveFn;

    { ── 数据面 ── }
    { AHome = 会话 Home（预览现取用；loop 换绑后可能晚于本单元构造，故按参
      传入而不是构造注入） }
    procedure SetMetas(const AMetas: TSessionMetaArray; const ANow,
      AHome: string);
    { P2-166 会话名册：注入与 /resume 同源的只读 meta 镜像；空表也打开
      （显式命令必须有可见反馈），过滤按 Id（名册无标题列） }
    procedure SetRoster(const AMetas: TSessionMetaArray; const ANow,
      AHome: string);
    { P2-166 名册 fail-soft：ListRecent 缺席/异常时开一个只显示原因的空名册 }
    procedure SetRosterUnavailable(const AReason: string);
    { 换绑 Home / 换列表后作废预览缓存（预览按 AHome 现取） }
    procedure InvalidatePreview;
    procedure RefreshPreview(const AHome: string);
    procedure RebuildLowerCache;
    { S26：按过滤串重建 filtered 下标映射；无匹配时 clamp 选中到 0。
      映射构造单源见 session.picker（TuiPickerFilteredIndices 纯构造）；
      本方法仅持锁执行（武装解除 + 小写列失步自愈 + 整体赋回 + 选中钳制）。
      AKeepSel：过滤串变化时按当前选中会话 Id 锚定（opencode/grok-build
      同款；仅键路过滤用——结构性重载/删除后由 Index 钳制收敛）。 }
    procedure RebuildFilter(AKeepSel: Boolean = False);

    { ── 判据/派生 ── }
    function SelectedId: string;
    function PreviewRows: TStringArray;
    { 视口滚动顶（显示行序，含组头；门测断言滚动跟随） }
    function ScrollTop: Integer;
    function NowIso: string;
    function DayNum(const ADatePart: string): Int64;
    function GroupOf(const AUpdatedAt: string): Integer;
    procedure DisplayModel(out ATotal, ASelRow: Integer);
    procedure EnsureVisible;

    { ── 执行面（键路入口）── }
    procedure Delete;
    procedure EnterSubmodal(AMove: Boolean);
    procedure ExitSubmodal(AMove: Boolean);
    function EditText: string;
    function PrepareSubmit(AMove: Boolean; out ATarget: Integer;
      out ACur, ANew: string): Boolean;
    procedure BeginRename;
    procedure SubmitRename;
    procedure BeginMove;
    procedure SubmitMove;
    function RenameText: string;
    function MoveText: string;
    { 两个子模态是否活动（门测直测面；键路只读这两件） }
    function RenameModeActive: Boolean;
    function MoveModeActive: Boolean;

    { ── 键路：重命名子模态 → 迁移子模态 → 抽屉主域（三段顺序消费，
      模态互斥由键路顺序保证）；返回值 = effect 条数（0 也要认），
      AHandled=False = 域外，调用方照常落后续键路。 }
    function KeyOp(const AHome: string; const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;

    { ── 渲染面 ── }
    procedure Render(ABuf: TBuffer; const ALayout: TSessionLayout);
  private
    FPicker: TSessionPickerData;
    { K84：行内重命名子模态（opencode DialogSessionRename 锚——预填当前题
      + Enter 提交 / Esc 取消；编辑器复用 core IInputEditor） }
    FRenameMode: Boolean;
    FRenameEditor: IInputEditor;
    FRenameTarget: Integer;   { FPicker.Filtered 下标 }
    FRenameFailHint: Boolean;
    FOnPickerRename: TPickerRenameFn;
    { K93：picker 跨根迁移子模态（opencode dialog-move-session 锚；与
      rename 模态互斥共用单行编辑器——键路先到先消费结构保证不同时活动） }
    FMoveMode: Boolean;
    FMoveWithChanges: Boolean;   { K99：Ctrl+T 切换——随迁未提交变更 }
    FMoveTarget: Integer;     { FPicker.Metas 下标 }
    FMoveFailHint: Boolean;
    FOnPickerMove: TPickerMoveFn;
    FOnPickerDelete: TDeleteSessionFn;
    FState: PTuiState;         { 会话 reducer 状态（只读借用） }
    FTheme: TTuiTheme;         { 渲染配色（借用） }
    FSetCopyHint: TSetCopyHintFn;  { 瞬态提示窄口（借用） }

    { 抽屉消息落账单源：全部走 reducer（抽屉动作均非打字刷新动作，编辑面
      不参与）。ANowSec 固定 0——reducer 只在 taScrollBy/taScrollToRow 用
      它，Recent 动作不经滚动流，与原 ApplyMsg(..., FClock.NowSec) 等价。 }
    function ApplyMsg(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;
  end;

implementation

uses
  nextpas.core.time,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.tui.style,
  code888.protocol.types,
  code888.tui.port,
  code888.tui.session.input;

constructor TPickerCtl.Create(AState: PTuiState; const ATheme: TTuiTheme;
  ASetCopyHint: TSetCopyHintFn);
begin
  inherited Create;
  FState := AState;
  FTheme := ATheme;
  FSetCopyHint := ASetCopyHint;
  SessionPickerDataInit(FPicker);
  FRenameMode := False;
  FRenameTarget := -1;
  FRenameFailHint := False;
  { K93：move 子模态初值（编辑器与 rename 共用实例，模态互斥） }
  FMoveMode := False;
  FMoveTarget := -1;
  FMoveFailHint := False;
  FRenameEditor := TInputEditor.NewWithMaxLines(1)
    .WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface))
    as IInputEditor;
end;

destructor TPickerCtl.Destroy;
begin
  FRenameEditor := nil;
  inherited Destroy;
end;

procedure TPickerCtl.SetTheme(const ATheme: TTuiTheme);
begin
  FTheme := ATheme;
  if FRenameEditor <> nil then
    FRenameEditor.WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface));
end;

procedure TPickerCtl.SetDeleteFn(AFn: TDeleteSessionFn);
begin
  FOnPickerDelete := AFn;
end;

procedure TPickerCtl.SetRenameFn(AFn: TPickerRenameFn);
begin
  FOnPickerRename := AFn;
end;

procedure TPickerCtl.SetMoveFn(AFn: TPickerMoveFn);
begin
  FOnPickerMove := AFn;
end;

function TPickerCtl.DeleteFn: TDeleteSessionFn;
begin
  Result := FOnPickerDelete;
end;

function TPickerCtl.RenameFn: TPickerRenameFn;
begin
  Result := FOnPickerRename;
end;

function TPickerCtl.MoveFn: TPickerMoveFn;
begin
  Result := FOnPickerMove;
end;

function TPickerCtl.ApplyMsg(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatchMsg(FState^, AMsg, AEffects, 0);
end;

{ ── 数据面 ──────────────────────────────────────────────────────────── }

procedure TPickerCtl.SetMetas(const AMetas: TSessionMetaArray;
  const ANow, AHome: string);
var
  LI: Integer;
begin
  FState^.Recent.Mode := rmRecent;
  FState^.Recent.Hint := '';
  FPicker.Metas := AMetas;
  RebuildLowerCache;
  FState^.Recent.Filter := '';
  FPicker.NowIso := ANow;
  FPicker.ScrollTop := 0;
  { 武装解除由尾部分支 RebuildFilter 经 Disarm 覆盖（同值幂等，
    此处不重复落账）。 }
  { S31：默认选中第一个非空会话（新开的空会话排首但无恢复价值，
     Enter 直接跳过它到最近有历史的会话） }
  FState^.Recent.Sel := 0;
  for LI := 0 to System.Length(FPicker.Metas) - 1 do
    if FPicker.Metas[LI].MessageCount > 0 then
    begin
      FState^.Recent.Sel := LI;
      Break;
    end;
  FState^.Recent.Open := System.Length(AMetas) > 0;
  RebuildFilter;
  FPicker.PreviewId := '';
  RefreshPreview(AHome);
end;

procedure TPickerCtl.InvalidatePreview;
begin
  FPicker.PreviewId := '';
  SetLength(FPicker.PreviewLines, 0);
end;

{ P2-166 名册注入：与 SetMetas 同构，差别只在模式位/过滤口径/空库行为。
  空库也置 Open=True——`/sessions` 是显式命令，静默不开等于无响应。 }
procedure TPickerCtl.SetRoster(const AMetas: TSessionMetaArray;
  const ANow, AHome: string);
var
  LI, LC: Integer;
begin
  FState^.Recent.Mode := rmRoster;
  FState^.Recent.Hint := '';
  FPicker.Metas := AMetas;
  RebuildLowerCache;
  FState^.Recent.Filter := '';
  FPicker.NowIso := ANow;
  FPicker.ScrollTop := 0;
  { 当前会话优先预选（名册里一眼看到「我在这」）；否则同 /resume 口径
    选第一个非空会话（新开的空会话无恢复价值）。 }
  LC := -1;
  for LI := 0 to System.Length(FPicker.Metas) - 1 do
    if (FPicker.Metas[LI].Id <> '') and
      (FPicker.Metas[LI].Id = FState^.Status.SessionId) then
    begin
      LC := LI;
      Break;
    end;
  if LC < 0 then
    for LI := 0 to System.Length(FPicker.Metas) - 1 do
      if FPicker.Metas[LI].MessageCount > 0 then
      begin
        LC := LI;
        Break;
      end;
  if LC < 0 then
    LC := 0;
  FState^.Recent.Sel := LC;
  FState^.Recent.Open := True;
  RebuildFilter;
  FPicker.PreviewId := '';
  RefreshPreview(AHome);
end;

{ P2-166 fail-soft：快照口缺席/抛异常时不留白屏，也不落回新会话；
  清空数据面并给一句原因，Esc 可正常关闭。 }
procedure TPickerCtl.SetRosterUnavailable(const AReason: string);
begin
  FState^.Recent.Mode := rmRoster;
  FState^.Recent.Filter := '';
  FState^.Recent.Sel := 0;
  FState^.Recent.Hint := AReason;
  FState^.Recent.Open := True;
  FPicker.Metas := nil;
  FPicker.Filtered := nil;
  FPicker.LowerIds := nil;
  FPicker.LowerTitles := nil;
  FPicker.ScrollTop := 0;
  FPicker.NowIso := '';
  FPicker.PreviewId := '';
  SetLength(FPicker.PreviewLines, 0);
end;

{ 小写列缓存重建单源见 session.picker（纯构造整体赋回）。 }
procedure TPickerCtl.RebuildLowerCache;
begin
  TuiPickerBuildLower(FPicker.Metas, FPicker.LowerIds, FPicker.LowerTitles);
end;

{ S26：按过滤串重建 filtered 下标映射；无匹配时 clamp 选中到 0。
  映射构造单源见 session.picker（TuiPickerFilteredIndices 纯构造）；
  本方法仅持锁执行（武装解除 + 小写列失步自愈 + 整体赋回 + 选中钳制）。 }
procedure TPickerCtl.RebuildFilter(AKeepSel: Boolean);
var
  LN, LI: Integer;
  LKeepId: string;
begin
  { K62 武装解除单源见 session.picker（Disarm 纯面：清武装+清瞬态提示）。 }
  SessionPickerDisarm(FPicker);
  LKeepId := '';
  if AKeepSel and (FState^.Recent.Sel >= 0) and
    (FState^.Recent.Sel < System.Length(FPicker.Filtered)) then
    LKeepId := FPicker.Metas[FPicker.Filtered[FState^.Recent.Sel]].Id;
  { 小写列失步自愈（等长不变量；异常路径重建后继续） }
  if System.Length(FPicker.LowerIds) <> System.Length(FPicker.Metas) then
    RebuildLowerCache;
  if FState^.Recent.Mode = rmRoster then
    FPicker.Filtered := TuiRosterFilteredIndices(FPicker.LowerIds,
      LowerCase(FState^.Recent.Filter))
  else
    FPicker.Filtered := TuiPickerFilteredIndices(FPicker.LowerIds,
      FPicker.LowerTitles, LowerCase(FState^.Recent.Filter));
  LN := System.Length(FPicker.Filtered);
  if AKeepSel then
  begin
    FState^.Recent.Sel := 0;
    if LKeepId <> '' then
      for LI := 0 to LN - 1 do
        if FPicker.Metas[FPicker.Filtered[LI]].Id = LKeepId then
        begin
          FState^.Recent.Sel := LI;
          Break;
        end;
  end
  else if (FState^.Recent.Sel < 0) or (FState^.Recent.Sel >= LN) then
    FState^.Recent.Sel := 0;
end;

{ K4.4 压缩段显示侧推导（调用方薄装配）：复用 EK_META_COMPACTED 决策事件——
  无压缩决策即 0（不打扰）；有则数 = 日志追加消息 − 快照现存（钳零）。
  tui 不解析 payload JSON（分层：JSON 归 session/protocol）；回滚混入时轻微
  高估，见 Plan K4.4 事实修正。O(事件数)，预览已全量加载会话，零新增 IO。 }
function TuiPreviewCompactedTotal(S: TSession;
  const Snap: TSessionSnapshot): Integer;
var
  I, LAppended: Integer;
  LHasCompact: Boolean;
begin
  Result := 0;
  if S = nil then
    Exit;
  LAppended := 0;
  LHasCompact := False;
  for I := 0 to S.EventCount - 1 do
  begin
    if S.GetEvent(I).Kind = EK_MESSAGE_APPENDED then
      Inc(LAppended)
    else if S.GetEvent(I).Kind = EK_META_COMPACTED then
      LHasCompact := True;
  end;
  if not LHasCompact then
    Exit;
  Result := LAppended - Snap.MessageCount;
  if Result < 0 then
    Result := 0;
end;

{ 预览按选中项现取（会话文件读一次，6 行压缩档 + 压缩计数；异常 fail-soft
  成空预览；AHome 空 = 无 Home 可读，留空）。 }
procedure TPickerCtl.RefreshPreview(const AHome: string);
var
  Id: string;
  S: TSession;
  Snap: TSessionSnapshot;
begin
  Id := SelectedId;
  if Id = FPicker.PreviewId then
    Exit;
  FPicker.PreviewId := Id;
  SetLength(FPicker.PreviewLines, 0);
  if (Id = '') or (AHome = '') then
    Exit;
  try
    S := code888.session.LoadSessionById(AHome, Id);
  except
    Exit;
  end;
  try
    try
      Snap := S.SnapshotOf('preview');
      FPicker.PreviewLines := SessionViewReviewTranscriptEx(Snap.Messages, 6,
        TuiPreviewCompactedTotal(S, Snap));
    except
      SetLength(FPicker.PreviewLines, 0);
    end;
  finally
    S.Free;
  end;
end;

{ ── 判据/派生 ────────────────────────────────────────────────────────── }

function TPickerCtl.SelectedId: string;
begin
  Result := '';
  if not FState^.Recent.Open then
    Exit;
  if (FState^.Recent.Sel < 0) or
    (FState^.Recent.Sel >= System.Length(FPicker.Filtered)) then
    Exit;
  Result := FPicker.Metas[FPicker.Filtered[FState^.Recent.Sel]].Id;
end;

function TPickerCtl.PreviewRows: TStringArray;
begin
  Result := Copy(FPicker.PreviewLines, 0, System.Length(FPicker.PreviewLines));
end;

function TPickerCtl.ScrollTop: Integer;
begin
  Result := FPicker.ScrollTop;
end;

function TPickerCtl.NowIso: string;
begin
  if FPicker.NowIso <> '' then
    Result := FPicker.NowIso
  else
    Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

function TPickerCtl.DayNum(const ADatePart: string): Int64;
begin
  Result := TuiPickerDayNum(ADatePart);
end;

function TPickerCtl.GroupOf(const AUpdatedAt: string): Integer;
begin
  Result := TuiPickerGroupOf(NowIso, AUpdatedAt);
end;

{ 显示行模型：每组先占一行组头，条目随后；ASelRow = 当前选中条目的
  显示行号（滚动跟随基准）。分组序列备好后累加单源见 session.picker。 }
procedure TPickerCtl.DisplayModel(out ATotal, ASelRow: Integer);
var
  LI: Integer;
  LGroups: array of Integer;
begin
  System.SetLength(LGroups, System.Length(FPicker.Filtered));
  for LI := 0 to System.Length(FPicker.Filtered) - 1 do
    LGroups[LI] := GroupOf(FPicker.Metas[FPicker.Filtered[LI]].UpdatedAt);
  TuiPickerDisplayModel(LGroups, FState^.Recent.Sel, ATotal, ASelRow);
end;

{ 视口滚动跟随：选中显示行出窗即平移；越界收敛。跟随单源见 session.picker。 }
procedure TPickerCtl.EnsureVisible;
var
  LTotal, LSelRow: Integer;
begin
  if FState^.Recent.Mode = rmRoster then
  begin
    { 名册是平坦列表（无组头行）：显示行号 = 选中下标。 }
    FPicker.ScrollTop := TuiPickerFollowTop(FPicker.ScrollTop,
      System.Length(FPicker.Filtered), FState^.Recent.Sel);
    Exit;
  end;
  DisplayModel(LTotal, LSelRow);
  FPicker.ScrollTop := TuiPickerFollowTop(FPicker.ScrollTop, LTotal, LSelRow);
end;

{ ── 执行面 ──────────────────────────────────────────────────────────── }

{ 两段式删除：首按武装（标题行提示），再按执行回调——锚 opencode
  「press again to confirm」；成功本地摘除重过滤，失败瞬态提示。
  镜像摘除单源见 session.picker（DeleteShift 整体落账 + 失步自愈）。 }
procedure TPickerCtl.Delete;
var
  LMIdx: Integer;
  LId: string;
  LRebuild: Boolean;
begin
  if (FState^.Recent.Sel < 0) or
    (FState^.Recent.Sel >= System.Length(FPicker.Filtered)) then
    Exit;
  if FPicker.DeleteArmSel <> FState^.Recent.Sel then
  begin
    FPicker.DeleteArmSel := FState^.Recent.Sel;
    FPicker.DeleteFailHint := False;
    Exit;
  end;
  { 二按确认：武装解除单源见 session.picker（Disarm 纯面；
    此处 FailHint 恒 False（武装时已清、失败赋值在其后），与旧内联一致）。 }
  SessionPickerDisarm(FPicker);
  if FOnPickerDelete = nil then
    Exit;
  LMIdx := FPicker.Filtered[FState^.Recent.Sel];
  LId := FPicker.Metas[LMIdx].Id;
  if not FOnPickerDelete(LId) then
  begin
    FPicker.DeleteFailHint := True;
    Exit;
  end;
  TuiPickerDeleteShift(FPicker.Metas, FPicker.LowerIds, FPicker.LowerTitles,
    LMIdx, LRebuild);
  if LRebuild then
    RebuildLowerCache;
  RebuildFilter;
  EnsureVisible;
end;

{ picker 子模态参数化单源（rename/move 守卫/映射/预填/提交前检共用）。
  目标挑选单源见 session.picker（SubmodalTarget 纯挑选；-1 = 拒）；
  本方法仅持锁执行（模式落账 + 编辑器预填）。 }
procedure TPickerCtl.EnterSubmodal(AMove: Boolean);
var
  LTarget: Integer;
  LSeed: string;
begin
  if AMove then
    LTarget := TuiPickerSubmodalTarget(FState^.Recent.Sel, FPicker.Filtered,
      FOnPickerMove <> nil)
  else
    LTarget := TuiPickerSubmodalTarget(FState^.Recent.Sel, FPicker.Filtered,
      FOnPickerRename <> nil);
  if (LTarget < 0) or (LTarget >= System.Length(FPicker.Metas)) then
    Exit;
  if AMove then
  begin
    FMoveTarget := LTarget;
    FMoveMode := True;
    FMoveFailHint := False;
    FMoveWithChanges := False;
    LSeed := FPicker.Metas[LTarget].Root;
  end
  else
  begin
    FRenameTarget := LTarget;
    FRenameMode := True;
    FRenameFailHint := False;
    LSeed := FPicker.Metas[LTarget].Title;
  end;
  FRenameEditor.ReplaceContent(LSeed, System.Length(LSeed));
end;

procedure TPickerCtl.ExitSubmodal(AMove: Boolean);
begin
  if AMove then
  begin
    FMoveMode := False;
    FMoveTarget := -1;
    FMoveFailHint := False;
  end
  else
  begin
    FRenameMode := False;
    FRenameTarget := -1;
    FRenameFailHint := False;
  end;
end;

function TPickerCtl.EditText: string;
begin
  Result := string(FRenameEditor.Content);
end;

{ 提交前检单源：越界守卫/空值温和拒/同值幂等退出；True=可调回调。
  决策单源见 session.picker（SubmitOp 纯决策；idempotent 由本方法关子模态）。 }
function TPickerCtl.PrepareSubmit(AMove: Boolean; out ATarget: Integer;
  out ACur, ANew: string): Boolean;
var
  LOp: TSessionPickerSubmitOp;
  LMode: Boolean;
begin
  Result := False;
  ATarget := -1;
  ACur := '';
  ANew := string(FRenameEditor.Content);
  if AMove then
  begin
    LMode := FMoveMode;
    ATarget := FMoveTarget;
    if (ATarget >= 0) and (ATarget < System.Length(FPicker.Metas)) then
      ACur := FPicker.Metas[ATarget].Root;
    LOp := TuiPickerSubmitOp(True, LMode, ATarget,
      System.Length(FPicker.Metas), ACur, ANew);
  end
  else
  begin
    LMode := FRenameMode;
    ATarget := FRenameTarget;
    if (ATarget >= 0) and (ATarget < System.Length(FPicker.Metas)) then
      ACur := FPicker.Metas[ATarget].Title;
    LOp := TuiPickerSubmitOp(False, LMode, ATarget,
      System.Length(FPicker.Metas), ACur, ANew);
  end;
  case LOp of
    psoIdempotent:
      begin
        ExitSubmodal(AMove);
        Exit;
      end;
    psoOk:
      Exit(True);
  else
    Exit;
  end;
end;

{ K84：进入重命名子模态——编辑器预填选中项当前题（opencode DialogPrompt
  value=session()?.title 锚）；无回调能力或无效选中忽略 }
procedure TPickerCtl.BeginRename;
begin
  EnterSubmodal(False);
end;

{ K84：提交——空题温和拒（保持输入态不闪退）；回调 True 更新列表镜像
  即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TPickerCtl.SubmitRename;
var
  LNew, LCur: string;
  LTarget: Integer;
  LRebuild: Boolean;
begin
  if not PrepareSubmit(False, LTarget, LCur, LNew) then
    Exit;
  if not FOnPickerRename(FPicker.Metas[LTarget].Id, LNew) then
  begin
    FRenameFailHint := True;
    Exit;
  end;
  { 标题落账单源见 session.picker（整体落账 + 失步自愈）。 }
  TuiPickerRenameTitle(FPicker.Metas, FPicker.LowerTitles, LTarget, LNew,
    LRebuild);
  if LRebuild then
    RebuildLowerCache;
  ExitSubmodal(False);
  RebuildFilter;
  EnsureVisible;
end;

{ K93：进入迁移子模态——预填选中项当前物理根（改尾即得目标域；
  opencode dialog-move-session 预填语义对应）；无能力或无效选中忽略 }
procedure TPickerCtl.BeginMove;
begin
  EnterSubmodal(True);
end;

{ K93：提交——dst 与当前 Root 相同 → 幂等温和退出零回调（域层同键幂等
  的 UI 镜像，防误删行）；空 dst 温和拒保持输入态；回调 True 行移出本桶
  镜像即时可见 + 退出；False 瞬态提示保持模式可改后重试 }
procedure TPickerCtl.SubmitMove;
var
  LDst, LCur: string;
  LOutc: TSessionMoveOutcome;
  LTarget: Integer;
  LRebuild: Boolean;
begin
  if not PrepareSubmit(True, LTarget, LCur, LDst) then
    Exit;
  LOutc := FOnPickerMove(FPicker.Metas[LTarget].Id,
    FPicker.Metas[LTarget].WorkspaceKey, LDst, FMoveWithChanges);
  { B113：经 session 门面取迁移结果（实现节不直连 migration；等值比较，
    无拷贝，异常路径不变） }
  if LOutc = code888.session.smoFailed then
  begin
    FMoveFailHint := True;
    Exit;
  end
  else if LOutc = code888.session.smoMovedSourceDirty then
    FSetCopyHint('moved · source cleanup failed');
  { smoMoved → 下方成功路径（镜像移除重过滤） }
  { 成功（含部分成功）：条目已迁出本桶——从镜像移除并重过滤（选择越界回落由
    RebuildFilter 收敛）。摘除单源见 session.picker。 }
  TuiPickerDeleteShift(FPicker.Metas, FPicker.LowerIds, FPicker.LowerTitles,
    LTarget, LRebuild);
  if LRebuild then
    RebuildLowerCache;
  ExitSubmodal(True);
  RebuildFilter;
  EnsureVisible;
end;

function TPickerCtl.RenameText: string;
begin
  Result := EditText;
end;

function TPickerCtl.MoveText: string;
begin
  Result := EditText;
end;

function TPickerCtl.RenameModeActive: Boolean;
begin
  Result := FRenameMode;
end;

function TPickerCtl.MoveModeActive: Boolean;
begin
  Result := FMoveMode;
end;

{ ── 键路 ────────────────────────────────────────────────────────────── }

{ 抽屉键路三段（重命名子模态 → 迁移子模态 → 抽屉主域），顺序消费保证
  两个子模态互斥；决策单源见 session.input（SessionRenameKeyOp /
  SessionMoveKeyOp / SessionPickerKeyOp 三个纯决策），本方法仅持锁执行。
  返回值 = **effect 条数**（loop 按 N 逐条发），纯状态分支回 0；
  AHandled=False = 三段都域外，调用方照常落后续键路。 }
function TPickerCtl.KeyOp(const AHome: string; const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect; out AHandled: Boolean): Integer;
begin
  AHandled := False;
  Result := 0;

  { K84：重命名子模态键路——决策单源见 session.input（SessionRenameKeyOp
    纯决策）；本方法仅持锁执行（Esc 取消 / Enter 提交 / 其余全交编辑器；
    单行 Home/End/退格/undo 自理；Ctrl 组合忽略防误触全局语义）。
    B3a 附带：纯编辑器/子模态状态，零 effect（此前谎报 1）。 }
  case SessionRenameKeyOp(FRenameMode, AEv) of
    rkoPass:
      ; { 非重命名域 → 落后续段 }
    rkoCancel:
      begin
        ExitSubmodal(False);
        AHandled := True;
        Exit(0);
      end;
    rkoSubmit:
      begin
        { 解武装单源见 session.picker（Disarm 纯面；与 pkoUp/pkoDown 同源）。 }
        SessionPickerDisarm(FPicker);
        SubmitRename;
        AHandled := True;
        Exit(0);
      end;
    rkoEdit:
      begin
        FRenameEditor.HandleKey(AEv);
        AHandled := True;
        Exit(0);
      end;
    rkoIgnore:
      begin
        AHandled := True;
        Exit(0);
      end;
  end;

  { K93：迁移子模态键路——决策单源见 session.input（SessionMoveKeyOp
    纯决策，与重命名同构 + Ctrl+T 随迁开关）；模态互斥由键路顺序保证
    （rename 段先行吞键）。B3a 附带：同上，零 effect。 }
  case SessionMoveKeyOp(FMoveMode, AEv) of
    mvoPass:
      ; { 非迁移域 → 落后续段 }
    mvoCancel:
      begin
        ExitSubmodal(True);
        AHandled := True;
        Exit(0);
      end;
    mvoSubmit:
      begin
        { 解武装单源见 session.picker（Disarm 纯面）。 }
        SessionPickerDisarm(FPicker);
        SubmitMove;
        AHandled := True;
        Exit(0);
      end;
    mvoToggleChanges:
      begin
        FMoveWithChanges := not FMoveWithChanges;   { K99：随迁开关 }
        AHandled := True;
        Exit(0);
      end;
    mvoEdit:
      begin
        FRenameEditor.HandleKey(AEv);
        AHandled := True;
        Exit(0);
      end;
    mvoIgnore:
      begin
        AHandled := True;
        Exit(0);
      end;
  end;

  { S24 会话 picker 键路：决策单源见 session.input（SessionPickerKeyOp
    纯决策）；本方法仅持锁执行（↑↓ 选会话 / Home/End 跳首尾 /
    Ctrl+D 两段式删除 / Enter 恢复选中 / Esc 关闭）。
    B3a 附带：先置零——backspace/过滤字符/无效 Enter/Home/End 只改纯状态，
    零 effect；此前这些路径不置 Result（Home/End 谎报 1），loop 按未定义
    计数消费 Fx（与 S39 NavigateRoot 同类崩溃机制）。 }
  case SessionPickerKeyOp(FState^.Recent.Open, AEv, FState^.Recent.Sel,
    System.Length(FPicker.Filtered), FState^.Recent.Filter,
    FState^.Recent.Mode = rmRoster, FState^.Recent.Mode = rmRoster) of
    pkoPass:
      Exit(0);   { 域外 }
    pkoUp:
      begin
        { 武装解除单源见 session.picker（Disarm 纯面：清武装+清瞬态提示）。 }
        SessionPickerDisarm(FPicker);
        Result := ApplyMsg(TuiMsgRecentSelPrev(
          System.Length(FPicker.Filtered)), AEffects);
        EnsureVisible;
        RefreshPreview(AHome);
        AHandled := True;
        Exit;
      end;
    pkoDown:
      begin
        SessionPickerDisarm(FPicker);
        Result := ApplyMsg(TuiMsgRecentSelNext(
          System.Length(FPicker.Filtered)), AEffects);
        EnsureVisible;
        RefreshPreview(AHome);
        AHandled := True;
        Exit;
      end;
    pkoHome:
      begin
        { 回顶单源见 session.picker（Home 纯面：选中首+回顶+解武装）。 }
        SessionPickerHome(FState^.Recent, FPicker);
        RefreshPreview(AHome);
        AHandled := True;
        Exit(0);
      end;
    pkoEnd:
      begin
        { 选尾单源见 session.picker（End 纯面：选中尾+解武装）。 }
        SessionPickerEnd(FState^.Recent, FPicker);
        EnsureVisible;   { 纯状态，零 effect }
        RefreshPreview(AHome);
        AHandled := True;
        Exit(0);
      end;
    pkoEnter:
      begin
        { P2-166：当前会话自身恢复 = 空转（左树 Enter 同义）：只关面板，
          不产生切换 effect。 }
        if FPicker.Metas[FPicker.Filtered[FState^.Recent.Sel]].Id =
          FState^.Status.SessionId then
        begin
          if Assigned(FSetCopyHint) then
            FSetCopyHint('sessions: 当前会话已在视图');
          Result := ApplyMsg(TuiMsgSimple(taRecentClose), AEffects);
          AHandled := True;
          Exit;
        end;
        Result := ApplyMsg(TuiMsgRecentAction(
          FPicker.Metas[FPicker.Filtered[FState^.Recent.Sel]].Id), AEffects);
        AHandled := True;
        Exit;
      end;
    pkoEnterInvalid:
      begin
        AHandled := True;
        Exit(0);
      end;
    pkoClose:
      begin
        Result := ApplyMsg(TuiMsgSimple(taRecentClose), AEffects);
        AHandled := True;
        Exit;
      end;
    pkoFilterClear:
      begin
        { P2-166：名册 Esc 两段式第一段——清过滤串、保持面板打开。 }
        FState^.Recent.Filter := '';
        RebuildFilter(True);
        RefreshPreview(AHome);
        AHandled := True;
        Exit(0);
      end;
    pkoFilterBackspace:
      begin
        { S26：删过滤尾字符单源见 session.picker（FilterBackspace 纯面；
          空串删尾 no-op，关闭判定不在此）。 }
        SessionPickerFilterBackspace(FState^.Recent.Filter);
        RebuildFilter(True);
        RefreshPreview(AHome);
        AHandled := True;
        Exit(0);
      end;
    pkoFilterAppend:
      begin
        { S26：可打印字符追加过滤串单源见 session.picker（FilterAppend 纯面；
          空格保留；控制符忽略由决策侧守）。 }
        SessionPickerFilterAppend(FState^.Recent.Filter,
          UTF8EncodeToStr(AEv.Ch));
        RebuildFilter(True);
        RefreshPreview(AHome);
        AHandled := True;
        Exit(0);
      end;
    pkoDelete:
      begin
        Delete;
        AHandled := True;
        Exit(0);
      end;
    pkoRename:
      begin
        BeginRename;
        AHandled := True;
        Exit(0);
      end;
    pkoMove:
      begin
        BeginMove;
        AHandled := True;
        Exit(0);
      end;
    pkoIgnore:
      begin
        AHandled := True;
        Exit(0);
      end;
  else
    AHandled := False;   { 决策面新增分支的兜底：域外不夺键 }
  end;
end;

{ ── 渲染面 ──────────────────────────────────────────────────────────── }

procedure TPickerCtl.Render(ABuf: TBuffer; const ALayout: TSessionLayout);
begin
  { 整块单源见 session.view（RecentPickerRender / RosterRender 纯编排；
    分组基准经 NowIso 注入，与旧 GroupOf 同源）。 }
  if FState^.Recent.Mode = rmRoster then
  begin
    FPicker.CurrentId := FState^.Status.SessionId;
    SessionViewRosterRender(ABuf, ALayout, FPicker, FState^.Recent, FTheme)
  end
  else
    SessionViewRecentPickerRender(ABuf, ALayout, FPicker, FState^.Recent,
      NowIso, string(FRenameEditor.Content),
      FRenameMode, FRenameTarget, FRenameFailHint,
      FMoveMode, FMoveTarget, FMoveFailHint, FMoveWithChanges, FTheme);
end;

end.
