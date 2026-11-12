unit code888.tui.runtimeport.cells;

{**
 * M13 S23 cells — TRuntimeBridge 内聚分组（快照/流尾/confirm/折叠/多根/优化/工作区）。
 * 纯值记录 + 无锁 helper（调用方持桥锁）；字符串/数组经 const/var 透传零拷贝。
 * 磁盘语义仍由 code888.session 定义，本单元仅聚合投影与状态机。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.atomic,
  nextpas.core.base,
  code888.protocol,
  code888.session,
  code888.tui.port,
  code888.tui.foldpersist;

type
  { 快照镜像 cell（turn/UI 线程经桥锁交换；赋值即引用换出零拷贝。
    P1 读写分离：Version=读侧可见发布版（短锁内原子存，读侧无锁快查）；
    Seen=读侧游标（仅 UI 读线程写）；WriteSeq=全量发布写序列（原子++）；
    StreamSeq=流增量写序列（每 delta 原子++，无锁信号）。
    热路径只 bump StreamSeq/Version，不拷贝 Snap.Messages（引用零拷贝）） }
  TSnapshotMirror = record
    Snap: TSessionSnapshot;
    Version: Int64;
    Seen: Int64;
    WriteSeq: Int64;
    StreamSeq: Int64;
  end;

  { 流式尾 cell（K65/K66/K71/t02：thinking/text 双通道分段增量 + 挂起换装标志；
    追加零拷贝=存引用+容量倍增均摊O(1)，读按需一次定长拼接；
    与 Mirror.StreamSeq 配对成 SPSC 增量队列：turn 线程 push（持短锁）+ 原子++，
    UI 线程版本门控后持短锁 drain；端到端O(1)需t16/t18b，本单元不含 tick 全量消除） }
  TStreamTail = record
    Think: string; { 兼容前缀（新追加走分段；读合并；直接写仍可见） }
    Text: string;
    ThinkSegs: array of string;
    ThinkCount: Integer;
    ThinkTotal: Integer;
    TextSegs: array of string;
    TextCount: Integer;
    TextTotal: Integer;
    Phase: TStreamPhase;
    PendingWipe: Boolean;
  end;

  { confirm 状态盒（B3a：事件句柄留桥内，本盒仅待决问询值面；
    F-F always 通道：Approved + Always 即同形免问沉淀，
    B69 批准清空 feedback 规则保持——Always 不走 feedback 字段）。 }
  TConfirmBox = record
    Pending: Boolean;
    Answered: Boolean;
    Approved: Boolean;
    Feedback: string;
    Tool: string;
    Reason: string;
    InputJson: string;
    Always: Boolean;
  end;

  { 工作区只读视图（M7xD19 刀 3+4：工作树派生 + 执行上下文 note 独立） }
  TWorkspaceView = record
    State: string;
    Active: string;
    Note: string;
    Error: string;
    ExecNote: string;
  end;

  { 优化结果 cell（S33b：不占 turn 锁的独立版本队列） }
  TOptCell = record
    Busy: Boolean;
    Ok: Boolean;
    Result: string;
    Version: Int64;
    Seen: Int64;
  end;

  { 折叠 Id 缓存 cell（S41 会话内消息折叠 / S45b 左栏项目折叠：
    NewBound 读一次；写回 S41 走指纹 diff、S45b 走 efTreeFoldSave 事件；
    D-T1/T-T2：Warn 只记不弹的内存计数，展示面见 ROADMAP P2-167） }
  TFoldWarn = record
    TooLarge: Integer;
    BadJson: Integer;
    NonObject: Integer;
    BadVersion: Integer;
    { 补刀 M4：IO 失败计数（ECore/ENextPasError），与内容拒因分离，只记不弹。 }
    IoFail: Integer;
  end;
  TFoldCache = record
    Ids: TuiFoldIdArray;
    Warn: TFoldWarn;
  end;

{ 快照：整体赋值 + 版本++（调用方已持短锁；Version/WriteSeq 经原子存发布，
  读侧可无锁快查；Snap 整体引用换出零拷贝） }
procedure SnapshotStore(var M: TSnapshotMirror; const ASnap: TSessionSnapshot); inline;
{ 快照增量触碰：不拷贝 Snap，只 bump Version + StreamSeq（热路径每 delta 一次；
  调用方已持短锁与流追加同临界，发布为最后一步；零拷贝零堆分配） }
procedure SnapshotTouch(var M: TSnapshotMirror); inline;
{ 快照无锁快查：Version vs Seen 原子读（读侧无锁；True=可能有推新，需持锁再 Poll
  确认；False=必无推新，可跳过持锁。SPSC：Seen 仅读线程写，Version 仅写侧原子存） }
function SnapshotHasUpdate(var M: TSnapshotMirror): Boolean; inline;
{ 快照：版本推新即换出并标已读（True）；无推新 False }
function SnapshotPoll(var M: TSnapshotMirror; out ASnap: TSessionSnapshot): Boolean; inline;

{ 流尾：挂起换装消费 + 按 kind 分流；thinking/text 外 kind 不入通道。
  t02 增量：分段追加只存引用零拷贝（拷贝字节0≤O(delta)），容量倍增均摊O(1)；
  空 delta 只切相位不占段 }
procedure StreamTailAppend(var S: TStreamTail; const ADelta: TStreamDelta);
{ 流尾：脏即清并报 True（调用方版本++）；干净 False。
  脏=遗留/分段/相位/挂起任一；清保留分段容量复用，不缩数组 }
function StreamTailClearDirty(var S: TStreamTail): Boolean;
{ 流尾：置挂起换装（不清屏）；已置 False，未置 True（调用方版本++） }
function StreamTailMarkWipe(var S: TStreamTail): Boolean;
{ 流尾：读出双通道（按需一次定长拼接 O(total)，tick 级非 delta 级；
  无分段时回退引用零拷贝；端到端O(1)需t16/t18b） }
procedure StreamTailRead(const S: TStreamTail; out AThink, AText: string;
  out APhase: TStreamPhase);

{ confirm：无待决即建单并报 True；重入 False }
function ConfirmBegin(var C: TConfirmBox; const ATool, AReason,
  AInputJson: string): Boolean;
{ confirm：有待决即解决并报 True；无待决 False（no-op）。
  F-F：AAlways 仅批准有效（缺省 False，旧二元调用点零改仍编）。 }
function ConfirmResolve(var C: TConfirmBox; AApproved: Boolean;
  const AFeedback: string; AAlways: Boolean = False): Boolean;
{ confirm：拷贝展示文本 + 待决态（调用方已持锁） }
procedure ConfirmPollCopy(const C: TConfirmBox; out ATool, AReason,
  AInputJson: string; out APending: Boolean); inline;
{ confirm：取回答面（AskConfirm 唤醒路径；调用方已持锁；
  F-F always 通道直出，旧二元取口保留）。 }
procedure ConfirmTakeAnswer(const C: TConfirmBox; out AApproved: Boolean;
  out AFeedback: string); inline;
procedure ConfirmTakeAnswerAlways(const C: TConfirmBox; out AApproved: Boolean;
  out AFeedback: string; out AAlways: Boolean); inline;

{ 工作区：值面 → 状态条展示（unavailable 取 Error；ExecNote 独立拼接） }
function WorkspaceViewToInfo(const V: TWorkspaceView): TTuiWorkspaceInfo;

{ 优化：空闲即置忙并报 True；忙中重入 False }
function OptBegin(var O: TOptCell): Boolean;
{ 优化：回注结果 + 版本++ + 解忙 }
procedure OptDone(var O: TOptCell; const AOut: string; AOk: Boolean);
{ 优化：有推新即换出并标已读（True）；无推新 False }
function OptPoll(var O: TOptCell; out AText: string; out AOk: Boolean): Boolean;

{ 折叠：返回拷贝（防外部改写缓存；串引用零拷贝） }
function FoldTakeCopy(const C: TFoldCache): TuiFoldIdArray;
{ 折叠：精确重配并同步缓存（调用方落盘成功后） }
procedure FoldReplace(var C: TFoldCache; const AIds: array of string);
{ 折叠：清空缓存（NewBound/无绑定起点） }
procedure FoldClear(var C: TFoldCache); inline;

{ 多根最近聚合（K94：注册表就位且当前根隶属多目录项目 → 跨目录合并；
  否则单桶；单源排序 + 同 id 去重取最新 + 剔空 + 先滤后帽 32） }
function CollectRecentMetas(const AHome, ACurKey: string;
  ARegistry: TProjectRegistry): TSessionMetaArray;

{ 工作区只读派生下沉（桥仅持锁编排；.git 向上探测经 core fs，不触 workspace/git 域） }
{ R721 非仓文案单源（WorkspaceRefresh 双腿手写，改词须两改；
  此处叶常量唯一文本环 + 纯函数，两腿同词消费，门测同词钉住）。 }
const
  kCellNotGitPrefix = 'not a git repository: ';
function CellNotGitRepoText(const ARoot: string): string;
const
  kCellWorkspaceUnavailableState = 'unavailable';
const
  { T-14：会话装载相位（状态条 `ws=loading`；由桥的 ILoadPort 相位派生，
    不是 WorkspaceRefresh 的派生结果，取值独立单源）。 }
  kCellWorkspaceLoadingState = 'loading';
const
  kCellNoLogicalRootText = 'no logical root';
const
  kCellBoundWorktreeState = 'bound_worktree';
const
  kCellBoundMainState = 'bound_main';
function CellIsGitRepoPath(const APath: string): Boolean;
procedure WorkspaceRefresh(var V: TWorkspaceView; const ARoot, ABoundId: string);

{ 折叠 JSON 经本缝（桥不直连 foldpersist；const/var 透传零拷贝） }
function FoldIdsToJson(const AIds: array of string): string;
function FoldTryIdsFromJson(const AJson: string; out AIds: TuiFoldIdArray;
  out AErr: string): Boolean;
{ 折叠盘缓存下沉（读一次/原子写；fail-soft，无抛穿透） }
{ P2-167 折叠告警展示面纯函数（单源）：
  - `FoldWarnText`：累计计数 → 单行文（全零 → ''；只列非零分类，顺序固定）；
  - `FoldWarnDelta`：两快照差（计数单调递增；异常回退项按 0 处理）；
  - `FoldWarnAdd`：增量并入待交付计数（桥侧边沿触发队列）。 }
function FoldWarnText(const A: TFoldWarn): string;
function FoldWarnDelta(const ANow, APrev: TFoldWarn): TFoldWarn;
procedure FoldWarnAdd(var A: TFoldWarn; const AAdd: TFoldWarn);
procedure FoldCacheLoad(var C: TFoldCache; const AHome, AKey, ASessId: string);
function FoldCacheSave(var C: TFoldCache; const AHome, AKey, ASessId: string;
  const AIds: array of string): Boolean;

{ S45b 左栏折叠态盘缓存（工作区桶 tree/<wsKey>/fold.json，跨会话恒定；
  同一套 fail-soft 姿态：不存/坏文件/超帽/无键 → 空，异常不穿透主循环） }
procedure TreeFoldCacheLoad(var C: TFoldCache; const AHome, AKey: string);
function TreeFoldCacheSave(var C: TFoldCache; const AHome, AKey: string;
  const AJson: string): Boolean;

{ T4.6 编辑器导航态盘缓存：与 ui.json 同会话桶，独立文件
  editor-nav.json（不扩 fold 协议、不互踩）。内容是纯 JSON 字符串，
  语义解析/容错在 code888.tui.editor.navstate；本面只做原子读/写 +
  字节帽 + fail-soft（不存/坏文件/IO 失败 → 空/False，异常不穿透主循环）。 }
function NavCacheLoad(const AHome, AKey, ASessId: string): string;
function NavCacheSave(const AHome, AKey, ASessId, AJson: string): Boolean;

{ 词法根内判定本地单源（core.path 纯串；不触 workspace.permission） }
function CellPathWithinRoot(const ARoot, APath: string): Boolean; inline;
{ 补全基解析下沉（相对按会话根；绝对/逃逸回落根） }
function CellResolveListDirBase(const ARoot, ABase: string): string;
{ 迁移目标规整下沉（trim→绝对化→去尾分隔符） }
function CellNormalizeMoveDstRoot(const APath: string): string;
{ 末条用户文本下沉（G14 第二刀：只搬家不改签名；纯扫描，无锁无 IO；
  ContinueRun 的取值单源，桥仅编排委托）。 }
function CellLastUserText(ASession: TSession): string;

implementation

uses
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.path,
  nextpas.core.errors,
  nextpas.core.exception,
  nextpas.core.bytes.ops,
  nextpas.core.encoding,
  nextpas.core.text.conv;

procedure SnapshotStore(var M: TSnapshotMirror; const ASnap: TSessionSnapshot); inline;
begin
  M.Snap := ASnap;
  atomic_fetch_add_64(M.Version, 1);
  atomic_fetch_add_64(M.WriteSeq, 1);
end;

procedure SnapshotTouch(var M: TSnapshotMirror); inline;
begin
  atomic_fetch_add_64(M.Version, 1);
  atomic_fetch_add_64(M.StreamSeq, 1);
end;

function SnapshotHasUpdate(var M: TSnapshotMirror): Boolean; inline;
begin
  Result := atomic_load_64(M.Version) <> atomic_load_64(M.Seen);
end;

function SnapshotPoll(var M: TSnapshotMirror; out ASnap: TSessionSnapshot): Boolean; inline;
begin
  Result := False;
  if atomic_load_64(M.Version) = atomic_load_64(M.Seen) then
    Exit;
  ASnap := M.Snap;
  atomic_store_64(M.Seen, atomic_load_64(M.Version));
  Result := True;
end;

{ 容量倍增：均摊O(1)追加；零拷贝证据=复用已有容量，仅耗尽时 doubling }
function TailNextCap(AOldCap, ANeed: Integer): Integer; inline;
begin
  Result := AOldCap * 2;
  if Result < 4 then
    Result := 4;
  if Result < ANeed then
    Result := ANeed;
end;

procedure TailEnsureThinkCap(var S: TStreamTail; ANeed: Integer); inline;
begin
  if System.Length(S.ThinkSegs) < ANeed then
    System.SetLength(S.ThinkSegs, TailNextCap(System.Length(S.ThinkSegs), ANeed));
end;

procedure TailEnsureTextCap(var S: TStreamTail; ANeed: Integer); inline;
begin
  if System.Length(S.TextSegs) < ANeed then
    System.SetLength(S.TextSegs, TailNextCap(System.Length(S.TextSegs), ANeed));
end;

{ 分段追加：delta 文本只存引用，不做全串拷贝；空串不占段 }
procedure TailPushThink(var S: TStreamTail; const AText: string); inline;
begin
  if AText = '' then
    Exit;
  TailEnsureThinkCap(S, S.ThinkCount + 1);
  S.ThinkSegs[S.ThinkCount] := AText;
  Inc(S.ThinkCount);
  Inc(S.ThinkTotal, System.Length(AText));
end;

procedure TailPushText(var S: TStreamTail; const AText: string); inline;
begin
  if AText = '' then
    Exit;
  TailEnsureTextCap(S, S.TextCount + 1);
  S.TextSegs[S.TextCount] := AText;
  Inc(S.TextCount);
  Inc(S.TextTotal, System.Length(AText));
end;

{ 内容清空：释引用但保留分段容量复用；SetLength 不缩，无分配失败路径 }
procedure TailClearContent(var S: TStreamTail);
var
  LI: Integer;
begin
  S.Think := '';
  S.Text := '';
  for LI := 0 to S.ThinkCount - 1 do
    S.ThinkSegs[LI] := '';
  S.ThinkCount := 0;
  S.ThinkTotal := 0;
  for LI := 0 to S.TextCount - 1 do
    S.TextSegs[LI] := '';
  S.TextCount := 0;
  S.TextTotal := 0;
  S.Phase := spNone;
  S.PendingWipe := False;
end;

{ 一次定长拼接：单次 SetLength + Move（O(total)，无逐 delta 全串拷贝） }
function TailJoin(const ABase: string; const Segs: array of string;
  ACount, ATotal: Integer): string;
var
  LI, LL, LOff: Integer;
begin
  if (ACount <= 0) and (ABase = '') then
    Exit('');
  if ACount <= 0 then
    Exit(ABase);
  ATotal := ATotal + System.Length(ABase);
  if ATotal <= 0 then
    Exit('');
  System.SetLength(Result, ATotal);
  LOff := 0;
  if ABase <> '' then
  begin
    LL := System.Length(ABase);
    Move(ABase[1], Result[LOff + 1], LL * SizeOf(Char));
    LOff := LL;
  end;
  for LI := 0 to ACount - 1 do
  begin
    LL := System.Length(Segs[LI]);
    if LL = 0 then
      Continue;
    Move(Segs[LI][1], Result[LOff + 1], LL * SizeOf(Char));
    Inc(LOff, LL);
  end;
end;

procedure StreamTailAppend(var S: TStreamTail; const ADelta: TStreamDelta);
begin
  if S.PendingWipe and
     ((ADelta.Kind = sdkTextDelta) or (ADelta.Kind = sdkThinkingDelta)) then
    TailClearContent(S);
  case ADelta.Kind of
    sdkThinkingDelta:
      begin
        TailPushThink(S, ADelta.Text);
        S.Phase := spThinking;
      end;
    sdkTextDelta:
      begin
        TailPushText(S, ADelta.Text);
        S.Phase := spText;
      end;
  end;
end;

function StreamTailClearDirty(var S: TStreamTail): Boolean;
begin
  Result := (S.Text <> '') or (S.Think <> '') or (S.ThinkCount > 0) or
    (S.TextCount > 0) or (S.ThinkTotal > 0) or (S.TextTotal > 0) or
    (S.Phase <> spNone) or S.PendingWipe;
  if not Result then
    Exit;
  TailClearContent(S);
end;

function StreamTailMarkWipe(var S: TStreamTail): Boolean;
begin
  Result := not S.PendingWipe;
  if Result then
    S.PendingWipe := True;
end;

procedure StreamTailRead(const S: TStreamTail; out AThink, AText: string;
  out APhase: TStreamPhase);
begin
  AThink := TailJoin(S.Think, S.ThinkSegs, S.ThinkCount, S.ThinkTotal);
  AText := TailJoin(S.Text, S.TextSegs, S.TextCount, S.TextTotal);
  APhase := S.Phase;
end;

function ConfirmBegin(var C: TConfirmBox; const ATool, AReason,
  AInputJson: string): Boolean;
begin
  if C.Pending then
    Exit(False);
  C.Pending := True;
  C.Answered := False;
  C.Approved := False;
  C.Feedback := '';
  C.Always := False;
  C.Tool := ATool;
  C.Reason := AReason;
  C.InputJson := AInputJson;
  Result := True;
end;

function ConfirmResolve(var C: TConfirmBox; AApproved: Boolean;
  const AFeedback: string; AAlways: Boolean = False): Boolean;
begin
  if not C.Pending then
    Exit(False);
  C.Pending := False;
  C.Answered := True;
  C.Approved := AApproved;
  { B69 保持：批准恒清空 feedback；拒绝才带理由。
    F-F：always 仅批准有效，拒绝/无批准时恒清。 }
  if AApproved then
  begin
    C.Feedback := '';
    C.Always := AAlways;
  end
  else
  begin
    C.Feedback := AFeedback;
    C.Always := False;
  end;
  Result := True;
end;

procedure ConfirmPollCopy(const C: TConfirmBox; out ATool, AReason,
  AInputJson: string; out APending: Boolean); inline;
begin
  APending := C.Pending;
  ATool := C.Tool;
  AReason := C.Reason;
  AInputJson := C.InputJson;
end;

procedure ConfirmTakeAnswer(const C: TConfirmBox; out AApproved: Boolean;
  out AFeedback: string); inline;
begin
  AApproved := C.Approved;
  AFeedback := C.Feedback;
end;

procedure ConfirmTakeAnswerAlways(const C: TConfirmBox; out AApproved: Boolean;
  out AFeedback: string; out AAlways: Boolean); inline;
begin
  AApproved := C.Approved;
  AFeedback := C.Feedback;
  AAlways := C.Always and C.Approved;
end;

function WorkspaceViewToInfo(const V: TWorkspaceView): TTuiWorkspaceInfo;
begin
  Result := Default(TTuiWorkspaceInfo);
  if V.State = kCellWorkspaceUnavailableState then
  begin
    Result.State := kCellWorkspaceUnavailableState;
    Result.Note := V.Error;
  end
  else
  begin
    Result.State := V.State;
    Result.Active := V.Active;
    Result.Note := V.Note;
  end;
  if V.ExecNote <> '' then
  begin
    if Result.Note <> '' then
      Result.Note := Result.Note + '; ';
    Result.Note := Result.Note + V.ExecNote;
  end;
end;

function OptBegin(var O: TOptCell): Boolean;
begin
  if O.Busy then
    Exit(False);
  O.Busy := True;
  O.Ok := False;
  O.Result := '';
  Result := True;
end;

procedure OptDone(var O: TOptCell; const AOut: string; AOk: Boolean);
begin
  O.Result := AOut;
  O.Ok := AOk;
  Inc(O.Version);
  O.Busy := False;
end;

function OptPoll(var O: TOptCell; out AText: string; out AOk: Boolean): Boolean;
begin
  Result := False;
  if O.Version = O.Seen then
    Exit;
  AText := O.Result;
  AOk := O.Ok;
  O.Seen := O.Version;
  Result := True;
end;

function FoldTakeCopy(const C: TFoldCache): TuiFoldIdArray;
var
  LI: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(C.Ids));
  for LI := 0 to System.Length(C.Ids) - 1 do
    Result[LI] := C.Ids[LI];
end;

procedure FoldReplace(var C: TFoldCache; const AIds: array of string);
var
  LI: Integer;
begin
  C.Ids := nil;
  System.SetLength(C.Ids, System.Length(AIds));
  for LI := 0 to System.Length(AIds) - 1 do
    C.Ids[LI] := AIds[LI];
end;

procedure FoldClear(var C: TFoldCache); inline;
begin
  C.Ids := nil;
end;

function CollectRecentMetas(const AHome, ACurKey: string;
  ARegistry: TProjectRegistry): TSessionMetaArray;
var
  LAll, LOut: TSessionMetaArray;
  LKeys, LDirs: TStringArray;
  LBuckets: array of TSessionMetaArray;
  LI, LN, LP, LD, LTotal, LPos: Integer;

  function Seen(const AId: string): Boolean;
  var
    I: Integer;
  begin
    Result := False;
    for I := 0 to LN - 1 do
      if LOut[I].Id = AId then
        Exit(True);
  end;

begin
  LAll := nil;
  LDirs := nil;
  if ARegistry <> nil then
  begin
    LKeys := ARegistry.ProjectKeys;
    for LP := 0 to System.Length(LKeys) - 1 do
      if ARegistry.Contains(LKeys[LP], ACurKey) then
      begin
        LDirs := ARegistry.ListDirectories(LKeys[LP]);
        Break;
      end;
    if System.Length(LDirs) > 1 then
    begin
      SetLength(LBuckets, System.Length(LDirs));
      LTotal := 0;
      for LD := 0 to System.Length(LDirs) - 1 do
      begin
        LBuckets[LD] := ListSessionsRecent(AHome, LDirs[LD], 32, False);
        Inc(LTotal, System.Length(LBuckets[LD]));
      end;
      SetLength(LAll, LTotal);
      LPos := 0;
      for LD := 0 to System.Length(LBuckets) - 1 do
        for LI := 0 to System.Length(LBuckets[LD]) - 1 do
        begin
          LAll[LPos] := LBuckets[LD][LI];
          Inc(LPos);
        end;
    end;
  end;
  if System.Length(LDirs) <= 1 then
    LAll := ListSessionsRecent(AHome, ACurKey, 32, False)
  else
    SortSessionsByUpdatedDesc(LAll);
  SetLength(LOut, System.Length(LAll));
  LN := 0;
  for LI := 0 to High(LAll) do
  begin
    if SessionMetaHasMessages(LAll[LI]) and not Seen(LAll[LI].Id) then
    begin
      LOut[LN] := LAll[LI];
      Inc(LN);
    end;
  end;
  if LN > 32 then
    LN := 32;
  SetLength(LOut, LN);
  Result := LOut;
end;

{ R721 非仓文案单源实现（与 kCellNotGitPrefix 同词；改词即两腿同红）。 }
function CellNotGitRepoText(const ARoot: string): string;
begin
  Result := kCellNotGitPrefix + ARoot;
end;

{ core fs 向上探测 `.git`（文件或目录均命中；有界 64 层；失败 False） }
function CellIsGitRepoPath(const APath: string): Boolean;
var
  Cur, Cand: string;
  I, J, K: Integer;
begin
  Result := False;
  try
    Cur := ExcludeTrailingPathDelimiter(PathToSlash(APath));
    if Cur = '' then
      Exit(False);
    for I := 0 to 64 do
    begin
      Cand := PathJoin2(Cur, '.git');
      try
        if Exists(Cand) then
          Exit(True);
      except
        Exit(False);
      end;
      try
        if FileExists(Cand) then
          Exit(True);
      except
        Exit(False);
      end;
      K := 0;
      for J := 1 to System.Length(Cur) do
        if Cur[J] = '/' then
          K := J;
      if K <= 1 then
        Exit(False);
      Cur := Copy(Cur, 1, K - 1);
    end;
  except
    Result := False;
  end;
end;

{ 工作树只读派生（fail-closed unavailable；异常全收敛；零拷贝赋值） }
procedure WorkspaceRefresh(var V: TWorkspaceView; const ARoot, ABoundId: string);
begin
  V.Note := '';
  V.Error := '';
  if ARoot = '' then
  begin
    V.State := kCellWorkspaceUnavailableState;
    V.Active := '';
    V.Error := kCellNoLogicalRootText;
    Exit;
  end;
  try
    if ABoundId <> '' then
    begin
      V.State := kCellBoundWorktreeState;
      V.Active := ABoundId;
      if not CellIsGitRepoPath(ARoot) then
      begin
        V.State := kCellWorkspaceUnavailableState;
        V.Active := '';
        V.Error := CellNotGitRepoText(ARoot);
      end;
    end
    else
    begin
      if CellIsGitRepoPath(ARoot) then
      begin
        V.State := kCellBoundMainState;
        V.Active := '';
      end
      else
      begin
        V.State := kCellWorkspaceUnavailableState;
        V.Error := CellNotGitRepoText(ARoot);
      end;
    end;
  except
    on E: ECore do
    begin
      V.State := kCellWorkspaceUnavailableState;
      V.Error := E.Message;
    end;
    on E: ENextPasError do
    begin
      V.State := kCellWorkspaceUnavailableState;
      V.Error := E.Message;
    end;
    on E: Exception do
    begin
      V.State := kCellWorkspaceUnavailableState;
      V.Error := E.Message;
    end;
  end;
end;

function FoldIdsToJson(const AIds: array of string): string;
begin
  Result := TuiFoldIdsToJson(AIds);
end;

function FoldTryIdsFromJson(const AJson: string; out AIds: TuiFoldIdArray;
  out AErr: string): Boolean;
begin
  Result := TuiTryFoldIdsFromJson(AJson, AIds, AErr);
end;

{ P2-167：告警计数 → 单行展示文。全零回 ''（零值零噪音：调用方无需再判）。
  分类序固定 too-large → bad-json → non-object → bad-version → io-fail，
  只列非零项；总量 = 五类之和。 }
function FoldWarnText(const A: TFoldWarn): string;
var
  LParts: string;
  LTotal: Integer;

  procedure AddPart(const AName: string; ACount: Integer);
  begin
    if ACount <= 0 then
      Exit;
    if LParts <> '' then
      LParts := LParts + ' ';
    LParts := LParts + AName + '=' + IntToStr(ACount);
    Inc(LTotal, ACount);
  end;

begin
  LParts := '';
  LTotal := 0;
  AddPart('too-large', A.TooLarge);
  AddPart('bad-json', A.BadJson);
  AddPart('non-object', A.NonObject);
  AddPart('bad-version', A.BadVersion);
  AddPart('io-fail', A.IoFail);
  if LTotal = 0 then
    Exit('');
  Result := 'fold: warn ' + IntToStr(LTotal) + ' (' + LParts + ')';
end;

{ P2-167：两快照差 = 自 Aprev 以来新增的告警（计数单调递增；若某类被
  清零/回退（换绑重置）则按 0 计，绝不产出负数把展示面弄脏）。 }
function FoldWarnDelta(const ANow, APrev: TFoldWarn): TFoldWarn;

  function Diff(ANow, APrev: Integer): Integer; inline;
  begin
    if ANow > APrev then
      Result := ANow - APrev
    else
      Result := 0;
  end;

begin
  Result.TooLarge := Diff(ANow.TooLarge, APrev.TooLarge);
  Result.BadJson := Diff(ANow.BadJson, APrev.BadJson);
  Result.NonObject := Diff(ANow.NonObject, APrev.NonObject);
  Result.BadVersion := Diff(ANow.BadVersion, APrev.BadVersion);
  Result.IoFail := Diff(ANow.IoFail, APrev.IoFail);
end;

{ P2-167：增量并入待交付队列（桥侧每笔新告警只入队一次）。 }
procedure FoldWarnAdd(var A: TFoldWarn; const AAdd: TFoldWarn);
begin
  Inc(A.TooLarge, AAdd.TooLarge);
  Inc(A.BadJson, AAdd.BadJson);
  Inc(A.NonObject, AAdd.NonObject);
  Inc(A.BadVersion, AAdd.BadVersion);
  Inc(A.IoFail, AAdd.IoFail);
end;

{ 读绑定会话 ui.json → 缓存（不存在/坏文件/超帽 → 空；fail-soft，只记不弹） }
procedure FoldCacheLoad(var C: TFoldCache; const AHome, AKey, ASessId: string);
var
  LPath: string;
  LIds: TuiFoldIdArray;
  LErr: string;
begin
  FoldClear(C);
  if (ASessId = '') or (AHome = '') or (AKey = '') then
    Exit;
  LPath := PathJoin2(SessionPersistPath(AHome, AKey, ASessId), 'ui.json');
  try
    if not Exists(LPath) then
      Exit;
    if FileSize(LPath) > kFoldMaxBytes then
    begin
      Inc(C.Warn.TooLarge);
      Exit;
    end;
    if TuiTryFoldIdsFromJson(ReadFileText(LPath), LIds, LErr) then
      FoldReplace(C, LIds)
    else if LErr = kFoldBadVersionText then
      Inc(C.Warn.BadVersion)
    else if LErr = kFoldTooLargeText then
      Inc(C.Warn.TooLarge)
    else if LErr = kFoldRootNotObjectText then
      Inc(C.Warn.NonObject)
    else
      Inc(C.Warn.BadJson);
  except
    on E: ECore do
      Inc(C.Warn.IoFail);
    on E: ENextPasError do
      Inc(C.Warn.IoFail);
    on E: Exception do
      Inc(C.Warn.BadJson);
  end;
end;

{ 缓存 → ui.json 原子写（权威覆盖：内存态为唯一真源，落盘即归一后全量替换；
  删键（unfold）靠覆盖自然生效；双实例同桶末写胜出，残余 TOCTOU 书面冻结。
  失败静默；成功同步缓存；幂等重试。
  补刀 M1：返回 False=落盘失败（调用方不推进指纹，下拍重试）；无桶早退回 True） }
function FoldCacheSave(var C: TFoldCache; const AHome, AKey, ASessId: string;
  const AIds: array of string): Boolean;
var
  LDir, LPath: string;
  LMerged: TuiFoldIdArray;
begin
  Result := False;
  { 会话桶以SessId为桶主键；家目录/工作键缺席即无桶可写 }
  if (ASessId = '') or (AHome = '') or (AKey = '') then
  begin
    Result := True;
    Exit;
  end;
  LDir := SessionPersistPath(AHome, AKey, ASessId);
  LPath := PathJoin2(LDir, 'ui.json');
  try
    { 权威覆盖：归一即盘形（空集即清空，/new 残留收口）；
      不读盘上旧集——旧集参与会复活已删键（unfold-loss）。 }
    LMerged := TuiFoldSetNormalize(AIds);
    MkdirAll(LDir);
    WriteAtomic(LPath, StringToBytes(TuiFoldIdsToJson(LMerged)));
    FoldReplace(C, LMerged);
    Result := True;
  except
    on E: ECore do
      Inc(C.Warn.IoFail);
    on E: ENextPasError do
      Inc(C.Warn.IoFail);
    on E: Exception do
      Inc(C.Warn.BadJson);
  end;
end;

function CellPathWithinRoot(const ARoot, APath: string): Boolean; inline;
begin
  { K2.2: core 单源委托（旧名保留 inline 转发一版本；归一语义见 core 门测） }
  Result := PathWithinRoot(ARoot, APath);
end;

{ S45b 读左栏折叠态 → 缓存（工作区桶；不存/坏文件/超帽 → 空；fail-soft，只记不弹） }
procedure TreeFoldCacheLoad(var C: TFoldCache; const AHome, AKey: string);
var
  LPath: string;
  LIds: TuiFoldIdArray;
  LErr: string;
begin
  FoldClear(C);
  LPath := TreeFoldPersistPath(AHome, AKey);
  if LPath = '' then
    Exit;
  try
    if not Exists(LPath) then
      Exit;
    if FileSize(LPath) > kFoldMaxBytes then
    begin
      Inc(C.Warn.TooLarge);
      Exit;
    end;
    if TuiTryFoldIdsFromJson(ReadFileText(LPath), LIds, LErr) then
      FoldReplace(C, LIds)
    else if LErr = kFoldBadVersionText then
      Inc(C.Warn.BadVersion)
    else if LErr = kFoldTooLargeText then
      Inc(C.Warn.TooLarge)
    else if LErr = kFoldRootNotObjectText then
      Inc(C.Warn.NonObject)
    else
      Inc(C.Warn.BadJson);
  except
    on E: ECore do
      Inc(C.Warn.IoFail);
    on E: ENextPasError do
      Inc(C.Warn.IoFail);
    on E: Exception do
      Inc(C.Warn.BadJson);
  end;
end;

{ S45b 缓存 → tree/<wsKey>/fold.json 原子写。载荷是 reducer 已归一好的
  规范 JSON：这里过三道闸（无桶不写 / 超帽不写 / 解析不过不写），过了才
  落盘并回填缓存——坏载荷永远不落地。权威覆盖（禁跨桶；
  空载荷即清空；删键靠覆盖生效，不读旧集并集）。失败静默，只记不弹。
  补刀 M1：返回 False=落盘失败（调用方不推进指纹，下拍重试）；拒收早退回 True。 }
function TreeFoldCacheSave(var C: TFoldCache; const AHome, AKey: string;
  const AJson: string): Boolean;
var
  LPath, LDir: string;
  LIds, LMerged: TuiFoldIdArray;
  LErr: string;
begin
  Result := False;
  LPath := TreeFoldPersistPath(AHome, AKey);
  if (LPath = '') or (System.Length(AJson) > kFoldMaxBytes) then
  begin
    if (LPath <> '') and (System.Length(AJson) > kFoldMaxBytes) then
      Inc(C.Warn.TooLarge);
    Result := True;
    Exit;
  end;
  if not TuiTryFoldIdsFromJson(AJson, LIds, LErr) then
  begin
    if LErr = kFoldBadVersionText then
      Inc(C.Warn.BadVersion)
    else if LErr = kFoldTooLargeText then
      Inc(C.Warn.TooLarge)
    else if LErr = kFoldRootNotObjectText then
      Inc(C.Warn.NonObject)
    else
      Inc(C.Warn.BadJson);
    Result := True;
    Exit;
  end;
  LDir := FsPathDir(LPath);
  try
    { 权威覆盖：解析后归一即盘形；不读盘上旧集并集——旧集参与会复活已删键。 }
    LMerged := TuiFoldSetNormalize(LIds);
    MkdirAll(LDir);
    WriteAtomic(LPath, StringToBytes(TuiFoldIdsToJson(LMerged)));
    FoldReplace(C, LMerged);
    Result := True;
  except
    on E: ECore do
      Inc(C.Warn.IoFail);
    on E: ENextPasError do
      Inc(C.Warn.IoFail);
    on E: Exception do
      Inc(C.Warn.BadJson);
  end;
end;

function CellResolveListDirBase(const ARoot, ABase: string): string;
var
  NormRoot, NormCand: string;
begin
  if ABase = '' then
    Exit(ARoot);
  if (ABase = './') or (ABase = '.') then
    Exit(ARoot);
  if PathIsAbsolute(ABase) then
  begin
    NormCand := PathToSlash(PathNormalize(ABase));
    NormRoot := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(ARoot)));
    if (NormRoot <> '') and CellPathWithinRoot(NormRoot, NormCand) then
      Exit(ABase);
    Exit(ARoot);
  end;
  NormCand := PathToSlash(PathNormalize(PathJoinN([ARoot, ABase])));
  NormRoot := ExcludeTrailingPathDelimiter(PathToSlash(PathNormalize(ARoot)));
  if (NormRoot <> '') and CellPathWithinRoot(NormRoot, NormCand) then
    Exit(NormCand);
  Result := ARoot;
end;

function CellNormalizeMoveDstRoot(const APath: string): string;
begin
  Result := FsPathAbs(Trim(APath));
  if System.Length(Result) > 1 then
    Result := FsPathTrimSep(Result);
end;

function CellLastUserText(ASession: TSession): string;
var
  LI, LP: Integer;
  M: TMessage;
begin
  { G14 第二刀：自 runtimeport 原样下沉；只搬家不改签名。 }
  Result := '';
  if ASession = nil then
    Exit;
  for LI := ASession.MessageCount - 1 downto 0 do
  begin
    M := ASession.GetMessage(LI);
    if M.Role <> mrUser then
      Continue;
    for LP := 0 to High(M.Parts) do
      if M.Parts[LP].Kind = pkText then
        Result := Result + M.Parts[LP].Text;
    if Result <> '' then
      Break;
  end;
end;


{ ── T4.6 编辑器导航态盘缓存（同会话桶独立文件；纯 JSON 进出） ── }

function NavCacheLoad(const AHome, AKey, ASessId: string): string;
var
  LPath: string;
begin
  Result := '';
  if (ASessId = '') or (AHome = '') or (AKey = '') then
    Exit;
  LPath := PathJoin2(SessionPersistPath(AHome, AKey, ASessId),
    'editor-nav.json');
  try
    if not Exists(LPath) then
      Exit;
    if FileSize(LPath) > kFoldMaxBytes then
      Exit;
    Result := ReadFileText(LPath);
  except
    on E: ECore do
      Result := '';
    on E: ENextPasError do
      Result := '';
    on E: Exception do
      Result := '';
  end;
end;

function NavCacheSave(const AHome, AKey, ASessId, AJson: string): Boolean;
var
  LDir, LPath: string;
begin
  Result := False;
  if (ASessId = '') or (AHome = '') or (AKey = '') then
  begin
    Result := True;
    Exit;
  end;
  if System.Length(AJson) > kFoldMaxBytes then
    Exit;
  LDir := SessionPersistPath(AHome, AKey, ASessId);
  LPath := PathJoin2(LDir, 'editor-nav.json');
  try
    MkdirAll(LDir);
    WriteAtomic(LPath, StringToBytes(AJson));
    Result := True;
  except
    on E: ECore do
      Result := False;
    on E: ENextPasError do
      Result := False;
    on E: Exception do
      Result := False;
  end;
end;

end.
