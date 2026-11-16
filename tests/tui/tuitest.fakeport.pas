{ IRuntimePort 测试替身（调用记录供断言）：门测共享夹具，产品端口单元不含测试代码。 }
unit tuitest.fakeport;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.fs.base,
  nextpas.core.time,
  code888.runtime.jobs,
  code888.session,
  code888.tui.foldpersist,
  code888.tui.port,
  code888.tui.runtimeport;

type
  { 测试桩：记录全部调用，供断言（t09：直实现四窄口；旧别名兼容保留）。 }
  TFakeRuntimePort = class(TInterfacedObject, IRunPort, ISnapshotPort, IFoldPort,
    ITreeFoldPort, IWorkspacePort, IRuntimePort, IWorkspaceRead, IWorkflowPort,
    INavPort)
  public
    RunCalls: array of string;
    CancelCalls: Integer;
    { T4.6 导航态桩：LoadNavStateJson 回灌值 + SaveNavStateJson 记录
      （最后一次写入的 JSON + 调用次数）；测试据此做 round-trip 断言。 }
    FakeNavJson: string;
    NavSaveJson: string;
    NavSaveCalls: Integer;
    ResumeCalls: array of string;
    OptimizeCalls: array of string;
    StatusCalls: Integer;
    QuitCalls: Integer;
    AnswerCalls: array of Boolean;
    AnswerFeedbacks: array of string;
    FakeConfirmPending: Boolean;
    FakeConfirmTool: string;
    FakeConfirmReason: string;
    { 换绑同步缝测试注入：置位后 PollSnapshot 取一次预置快照
      （模拟桥 NewBound→SetMirror；默认关闭，既有行为不变） }
    PreloadedSnap: TSessionSnapshot;
    ServePreloaded: Boolean;
    { 会话只读面：预置 meta 列表 + 调用计数（左树/picker/completion 同源
      注入面；计数供"何时重读"断言） }
    RecentMetas: TSessionMetaArray;
    ListRecentCalls: Integer;
    { t01 只读仓储桩：同步返回预置值，供 Fake 注入断言 }
    RepoDiscoverCalls: array of string;
    DiffQueryRoots: array of string;
    DiffQueryRefs: array of string;
    FakeRepoRoot: string;
    FakeDiffHunks: TWorkspaceDiffHunkArray;
    FakeDiffError: string;
    FakeDiffOk: Boolean;
    { S45b 左栏折叠态：预置键集（首帧注回会话）+ 落盘载荷记录 }
    TreeFoldKeys: TuiFoldIdArray;
    TreeFoldSaves: array of string;
    { P3-bptui：断点面桩（管理表内存真源供窄口断言；False 注入位供
      失败路径断言——loop 侧转 efStatusNote，不抛）。
      缺省全 True（零改既有用例；失败注入须显式置 False）。 }
    BpTable: array of string;
    BpSetCalls: array of string;
    BpClearCalls: array of string;
    BpListCalls: Integer;
    FakeBpSetOk: Boolean;
    FakeBpClearOk: Boolean;
    FakeBpNote: string;
    { P3-panel row5：cap 预置（默认 False；True 即灰显腿）。 }
    FakeBpCapped: Boolean;
    { R-B37：always 驾驶舱桩（行文/清索引/调用数）。 }
    FakePermissionsNote: string;
    FakePermissionsClearIndex: Integer;
    FakePermissionsClearCalls: Integer;
    FakeMirroredPermissions: TStringArray;
    FakeMirrorCalls: Integer;
    FakeMirrorCleared: Boolean;
    FakeMirrorOk: Boolean;
    FakePermissionsAcceptIndex: Integer;
    FakePermissionsAcceptCalls: Integer;
    FakePermissionsAcceptNote: string;
    FakePermissionsRevokeIndex: Integer;
    FakePermissionsRevokeCalls: Integer;
    FakePermissionsRevokeNote: string;
    { R-B52：启动提示输入（待接受的项目层规则文本；空 = 无提示）。 }
    FakePendingProjectRules: TStringArray;
    { R-B54：项目 config 改动刷新桩态（默认无变化）。 }
    FakeProjectRefreshChanged: Boolean;
    FakeProjectRefreshRules: TStringArray;
    FakeProjectRefreshCalls: Integer;
    FakeAcceptRules: TStringArray;
    FakeAcceptRulesCalls: Integer;
    FakeAcceptRulesNote: string;
    { R-B58：已接受规则（面板数据源桩）。 }
    FakeAcceptedRules: TStringArray;
    { P2-6 jobs 宿主节拍泵桩（调用计数 + 预置收割数；默认 0=空表零行为）。 }
    JobsTickCalls: Integer;
    JobsTickResult: Integer;
    { P2-10 jobs slash 只读面桩表（内存真源 + 列表调用计数）。 }
    JobsTable: array of string;
    JobsListCalls: Integer;
    { E2-T1 读面桩（预置文本/状态/探测位/note；AByteLen 取 FakeReadText 实长。
      缺省 tfrOk + 空文本 + 无 NUL + 合法 UTF-8，既有用例零漂移）。 }
    FakeReadText: string;
    FakeReadStatus: TuiFileReadStatus;
    FakeReadHasNul: Boolean;
    FakeReadValidUtf8: Boolean;
    FakeReadNote: string;
    { E2-T1 读面记录：每次调用路径（数组长度即调用数）。 }
    ReadFileTextCalls: array of string;
    { E3-T7-α 指纹桩：预置 ok/size/mtime(ns)；False 时两出参归零（与桥同
      契约）；调用路径记录。 }
    FakeStatOk: Boolean;
    FakeStatSize: Int64;
    FakeStatMTime: Int64;
    StatFileCalls: array of string;
    { E3-T7-α watcher 桩：注册/注销记录 + 预置事件队列（先进先出；两数组
      同长；Poll 弹队首）。缺省 FakeWatchAddOk=True、队列空。 }
    FakeWatchAddOk: Boolean;
    WatchAddCalls: array of string;
    WatchRemoveCalls: array of string;
    WatchEventPaths: array of string;
    WatchEventKinds: array of TTuiWatchKind;
    { E2-T1 写面桩：预置 ok（constructor 置 True，失败注入须显式置 False）
      / note（恒回预置，缺省 ''，成功失败两路都可注入断言）。 }
    FakeFileSaveOk: Boolean;
    FakeFileSaveNote: string;
    { E2-T1 写面记录：路径与文本载荷双数组同长（长度即调用数）。 }
    FileSaveCalls: array of string;
    FileSaveTexts: array of string;
    { R25 异步保存窗口桩：>0 即写面内时延（在飞快照/单飞/退出排空腿用；
      0 = 旧行为逐字节同前）。FileSaveFinishes = 走完时延的次数（写完计数，
      供「Shutdown 等到在飞写完」断言）。 }
    FakeFileSaveDelayMs: Integer;
    FileSaveFinishes: Integer;
    { R25 真盘模式：置位即逐字走 shipped 写面单源 TuiFileSaveAtomic
      （runtimeport；§31 窄口体）真落盘 APath，ok/note 由真写结果给
      （FakeFileSaveOk/Note 不生效），供「作业线程 → 真原子写 → 交付」
      全链腿（探针 ③b / test_editor 真盘腿）；缺省关 = 内存桩不变。 }
    FakeFileSaveToDisk: Boolean;
    { R25 顺序证据：跨面单调序号（写面完成 / Quit 各记一笔，同一计数器），
      供「退出排空先于 Quit」断言（FileSaveFinishSeq < QuitSeq）。 }
    FakeOpSeq: Integer;
    FileSaveFinishSeq: Integer;
    QuitSeq: Integer;
    { E2-T1 外部编辑面桩：预置 ok（constructor 置 True）/退出码/三探测位/
      新文/note（恒回预置，缺省 ''）。 }
    FakeExternalEditOk: Boolean;
    FakeExternalExitCode: Integer;
    FakeExternalStale: Boolean;
    FakeExternalOverCap: Boolean;
    FakeExternalBad: Boolean;
    FakeExternalNewText: string;
    FakeExternalNote: string;
    { T-23：/model 选择面桩（记录每次切换；默认成功，可注入失败）。 }
    ModelSelectOk: Boolean;
    ModelSelectCalls: array of string;
    { T-31：workflow 窄口桩（列表/状态预置行文；run 记录 name + 可注入
      成功/失败；完成回执单槽模拟 TakeWorkflowResult）。 }
    FakeWorkflowListNote: string;
    WorkflowStatusCalls: array of string;
    FakeWorkflowStatusNote: string;
    WorkflowRunCalls: array of string;
    FakeWorkflowRunOk: Boolean;
    FakeWorkflowRunNote: string;
    FakeWorkflowResult: string;
    { E2-T1 外部编辑面记录：路径与种子文本双数组同长（长度即调用数）。 }
    ExternalEditCalls: array of string;
    ExternalEditSeeds: array of string;
    constructor Create;
    procedure RunRequest(const AText: string);
    procedure CancelRun;
    procedure ResumeSession(const AId: string);
    procedure NewSession;
    procedure ContinueRun;
    procedure OptimizePrompt(const AText: string);
    procedure RequestStatus;
    procedure Quit;
    function PollSnapshot(out Snap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    function PollConfirm(out ATool, AReason: string): Boolean; overload;
    function PollConfirm(out ATool, AReason, AInputJson: string): Boolean;
      overload;
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    { F-F：always 批准应答（批准 + Always 置位语义；桩面记一笔批准，
      与 TRuntimeBridge.AnswerConfirmAlways 同形，旧 IRuntimePort 组合口径） }
    procedure AnswerConfirmAlways;
    { T-23：/model 选择面桩（记录每次切换；默认成功，可注入失败）。 }
    function ModelChoices(out AChoices: TStringArray; out ANote: string): Boolean;
    function SelectModel(const AModel, AEffort: string; AResetModel,
      AEffortGiven: Boolean; out ANote: string): Boolean;
    function ListRecent: TSessionMetaArray;
    function ListDir(const ABase: string): TDirEntryArray;
    function ListDirFailed: Boolean;
    { P3-bptui：断点面二法（IRunPort 写一 + ISnapshotPort 读一；
      P2-47 加显式 enabled 入口，桩记 enabled 位；
      P2-61 删恒启用旧别名）。 }
    function BreakpointSetEnabled(const ATool, AInput: string;
      AEnabled: Boolean; out ANote: string): Boolean;
    function BreakpointClear(const AId: string;
      out ANote: string): Boolean;
    function BreakpointList(out ANote: string): Boolean;
    { P2-10 jobs slash 只读面桩（JobsTable 内存真源行文 `id state beat`；
      空表即 'no background jobs'，与桥同文）。 }
    function JobsList(out ANote: string): Boolean;
    { T-31 workflow 窄口桩。 }
    function WorkflowListNote: string;
    function WorkflowStatusNote(const AName: string): string;
    function StartWorkflowRun(const AName: string; out ANote: string): Boolean;
    function TakeWorkflowResult(out ANote: string): Boolean;
    { P3-panel row5：cap 回执桩（FakeBpCapped 预置，默认 False=不灰）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵桩（记一笔调用，回预置收割数）。 }
    function JobsTick: Integer;
    { R-B37：always 驾驶舱桩。 }
    function PermissionsList(out ANote: string): Boolean;
    function PermissionsClear(AIndex: Integer; out ANote: string): Boolean;
    function PermissionsAccept(AIndex: Integer; out ANote: string): Boolean;
    function PermissionsRevoke(AIndex: Integer; out ANote: string): Boolean;
    { R-B52：启动提示用的待接受清单桩（ISnapshotPort）。 }
    function PendingProjectRules: TStringArray;
    function RefreshProjectRules(out AChanged: Boolean): Boolean;
    function PermissionsAcceptRules(const ARules: TStringArray;
      out ANote: string): Boolean;
    function PermissionsAcceptedRules: TStringArray;
    function MirrorPermissions(const AKeys: array of string): Boolean;
    function ClearPermissions: Boolean;
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function LoadNavStateJson: string;
    function SaveNavStateJson(const AJson: string): Boolean;
    function TakeTreeFoldKeys: TuiFoldIdArray;
    function SaveTreeFoldJson(const AJson: string): Boolean;
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
    function RepoDiscover(const AStartPath: string): string;
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
    { E2-T1 窄口三法桩（IRunPort/IWorkspacePort 同签名；只回预置、不抛：
      读面回 FakeRead*，写面回 FakeFileSave*，外部编辑面回 FakeExternal*）。 }
    function ReadFileText(const APath: string; ACap: Int64; out AText: string;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote: string): TuiFileReadStatus;
    function StatFile(const APath: string; out ASize, AMTime: Int64): Boolean;
    function WatchAdd(const APath: string): Boolean;
    function WatchPoll(out APath: string; out AKind: TTuiWatchKind): Boolean;
    procedure WatchRemove(const APath: string);
    function FileSave(const APath, AText: string; out ANote: string): Boolean;
    function ExternalEditRun(const APath, ASeedText: string; ACap: Int64;
      out ANewText: string; out AExitCode: Integer;
      out AStale, ANewOverCap, ANewBad: Boolean;
      out ANote: string): Boolean;
  end;

implementation

constructor TFakeRuntimePort.Create;
begin
  inherited Create;
  FakeBpSetOk := True;
  FakeBpClearOk := True;
  { E2-T1 缺省全成功（零改既有用例；失败注入须显式置 False，同 FakeBp*Ok
    先例）：读面默认无 NUL + 合法 UTF-8，外部编辑默认退出码 0。 }
  FakeReadStatus := tfrOk;
  FakeReadValidUtf8 := True;
  { 指纹桩缺省「不存在」：预置文件须显式置 FakeStatOk，避免默认值被
    既有用例误当已存在。 }
  FakeStatOk := False;
  FakeStatSize := 0;
  FakeStatMTime := 0;
  FakeWatchAddOk := True;
  FakeFileSaveOk := True;
  FakeFileSaveDelayMs := 0;
  FakeFileSaveToDisk := False;
  FileSaveFinishes := 0;
  FakeOpSeq := 0;
  FileSaveFinishSeq := 0;
  QuitSeq := 0;
  FakeExternalEditOk := True;
  FakeExternalExitCode := 0;
  ModelSelectOk := True;
  { T-31：workflow 桩缺省全绿（列表/状态回空表同文，run 成功并给启动行），
    失败注入须显式置 False/改 FakeWorkflowRunNote。 }
  FakeWorkflowListNote := 'no workflows';
  FakeWorkflowStatusNote := 'no workflow runs';
  FakeWorkflowRunOk := True;
  FakeWorkflowRunNote := 'workflow fake started (1 phases)';
  FakeWorkflowResult := '';
end;

procedure TFakeRuntimePort.RunRequest(const AText: string);
begin
  System.SetLength(RunCalls, System.Length(RunCalls) + 1);
  RunCalls[System.Length(RunCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.CancelRun;
begin
  Inc(CancelCalls);
end;

procedure TFakeRuntimePort.ResumeSession(const AId: string);
begin
  System.SetLength(ResumeCalls, System.Length(ResumeCalls) + 1);
  ResumeCalls[System.Length(ResumeCalls) - 1] := AId;
end;

procedure TFakeRuntimePort.RequestStatus;
begin
  Inc(StatusCalls);
end;

procedure TFakeRuntimePort.OptimizePrompt(const AText: string);
begin
  System.SetLength(OptimizeCalls, System.Length(OptimizeCalls) + 1);
  OptimizeCalls[System.Length(OptimizeCalls) - 1] := AText;
end;

procedure TFakeRuntimePort.Quit;
begin
  Inc(QuitCalls);
  Inc(FakeOpSeq);
  QuitSeq := FakeOpSeq;
end;

procedure TFakeRuntimePort.NewSession;
begin
end;

procedure TFakeRuntimePort.ContinueRun;
begin
end;

function TFakeRuntimePort.PollSnapshot(out Snap: TSessionSnapshot): Boolean;
begin
  if ServePreloaded then
  begin
    ServePreloaded := False;
    Snap := PreloadedSnap;
    PreloadedSnap := Default(TSessionSnapshot);
    Exit(True);
  end;
  Snap := Default(TSessionSnapshot);
  Result := False;
end;

function TFakeRuntimePort.PollStreamTail(out AThink, AText: string): TStreamPhase;
begin
  AThink := '';
  AText := '';
  Result := spNone;
end;

function TFakeRuntimePort.PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
begin
  AText := '';
  AOk := False;
  Result := False;
end;

function TFakeRuntimePort.PollConfirm(out ATool, AReason: string): Boolean;
var
  LInput: string;
begin
  Result := PollConfirm(ATool, AReason, LInput);
end;

function TFakeRuntimePort.PollConfirm(out ATool, AReason,
  AInputJson: string): Boolean;
begin
  ATool := FakeConfirmTool;
  AReason := FakeConfirmReason;
  AInputJson := '';
  Result := FakeConfirmPending;
end;

procedure TFakeRuntimePort.AnswerConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  System.SetLength(AnswerCalls, System.Length(AnswerCalls) + 1);
  AnswerCalls[System.Length(AnswerCalls) - 1] := AApproved;
  System.SetLength(AnswerFeedbacks, System.Length(AnswerFeedbacks) + 1);
  AnswerFeedbacks[System.Length(AnswerFeedbacks) - 1] := AFeedback;
  FakeConfirmPending := False;
end;

procedure TFakeRuntimePort.AnswerConfirmAlways;
begin
  { F-F 桩语义：记一笔批准（与 AnswerConfirm(True,'') 同出口，B69 批准
    清空 feedback 规则保持），待决清零 }
  System.SetLength(AnswerCalls, System.Length(AnswerCalls) + 1);
  AnswerCalls[System.Length(AnswerCalls) - 1] := True;
  System.SetLength(AnswerFeedbacks, System.Length(AnswerFeedbacks) + 1);
  AnswerFeedbacks[System.Length(AnswerFeedbacks) - 1] := '';
  FakeConfirmPending := False;
end;

function TFakeRuntimePort.ModelChoices(out AChoices: TStringArray;
  out ANote: string): Boolean;
begin
  AChoices := nil;
  System.SetLength(AChoices, 1);
  AChoices[0] := 'fake-model';
  ANote := 'provider: fake; model: fake-model; effort: (default)';
  Result := True;
end;

function TFakeRuntimePort.SelectModel(const AModel, AEffort: string;
  AResetModel, AEffortGiven: Boolean; out ANote: string): Boolean;
var
  LFlags: string;
begin
  LFlags := '';
  if AResetModel then LFlags := LFlags + '1' else LFlags := LFlags + '0';
  if AEffortGiven then LFlags := LFlags + '1' else LFlags := LFlags + '0';
  System.SetLength(ModelSelectCalls, System.Length(ModelSelectCalls) + 1);
  ModelSelectCalls[System.Length(ModelSelectCalls) - 1] :=
    AModel + #10 + AEffort + #10 + LFlags;
  ANote := 'model: ' + AModel;
  Result := ModelSelectOk;
end;

function TFakeRuntimePort.ListRecent: TSessionMetaArray;
begin
  Inc(ListRecentCalls);
  Result := RecentMetas;
end;

function TFakeRuntimePort.ListDir(const ABase: string): TDirEntryArray;
begin
  Result := nil;
end;

function TFakeRuntimePort.ListDirFailed: Boolean;
begin
  Result := False;
end;

{ P3-bptui：断点面桩实现（表内存真源；同 Id 覆盖；缺席清幂等 True；
  Fake*Ok=False 注入失败（ANote 载 FakeBpNote），供 loop 回执断言；
  P2-47 显式 enabled 入口记单源载荷位；
  P2-54 单源：记键经 `TuiBreakpointSetPayloadBuildEx`（与 picker/loop
  同编解码，不手拼 on|off 后缀）；
  P2-61 删恒启用旧别名（旧语义由 BreakpointSetEnabled(...,True) 承载）。 }
function TFakeRuntimePort.BreakpointSetEnabled(const ATool, AInput: string;
  AEnabled: Boolean; out ANote: string): Boolean;
var
  I: Integer;
  LKey: string;
begin
  LKey := TuiBreakpointSetPayloadBuildEx(ATool, AInput, AEnabled);
  System.SetLength(BpSetCalls, System.Length(BpSetCalls) + 1);
  BpSetCalls[System.Length(BpSetCalls) - 1] := LKey;
  if not FakeBpSetOk then
  begin
    ANote := FakeBpNote;
    Exit(False);
  end;
  for I := 0 to System.Length(BpTable) - 1 do
    if System.Copy(BpTable[I], 1, System.Pos(#10, BpTable[I] + #10) - 1) = ATool then
    begin
      BpTable[I] := LKey;
      ANote := 'ok';
      Exit(True);
    end;
  System.SetLength(BpTable, System.Length(BpTable) + 1);
  BpTable[System.Length(BpTable) - 1] := LKey;
  ANote := 'ok';
  Result := True;
end;

function TFakeRuntimePort.BreakpointClear(const AId: string;
  out ANote: string): Boolean;
var
  I, J: Integer;
begin
  System.SetLength(BpClearCalls, System.Length(BpClearCalls) + 1);
  BpClearCalls[System.Length(BpClearCalls) - 1] := AId;
  if not FakeBpClearOk then
  begin
    ANote := FakeBpNote;
    Exit(False);
  end;
  for I := 0 to System.Length(BpTable) - 1 do
    if System.Copy(BpTable[I], 1, System.Pos(#10, BpTable[I] + #10) - 1) = AId then
    begin
      for J := I to System.Length(BpTable) - 2 do
        BpTable[J] := BpTable[J + 1];
      System.SetLength(BpTable, System.Length(BpTable) - 1);
      ANote := 'ok';
      Exit(True);
    end;
  ANote := code888.tui.port.TuiBpNoteAbsent;
  Result := True;
end;

function TFakeRuntimePort.BreakpointList(out ANote: string): Boolean;
var
  I, P: Integer;
begin
  Inc(BpListCalls);
  ANote := '';
  for I := 0 to System.Length(BpTable) - 1 do
  begin
    P := System.Pos(#10, BpTable[I] + #10);
    if I > 0 then
      ANote := ANote + ', ';
    { 行文与 runtime.breakpoint.BreakpointListNote 同形（'id on|off'；
      桩表无启停位，新建恒 on，见 P3-panel 面板解析口径）。 }
    ANote := ANote + System.Copy(BpTable[I], 1, P - 1) + ' on';
  end;
  if ANote = '' then
    ANote := 'no breakpoints';
  Result := True;
end;

function TFakeRuntimePort.BreakpointCapped(out ACapped: Boolean): Boolean;
begin
  ACapped := FakeBpCapped;
  Result := True;
end;

{ P2-10 jobs slash 只读面桩实现（见接口注）：JobsTable 行文直存
  （`id state beat` 预组串，逗点拼接）；空表即桥同文。 }
function TFakeRuntimePort.JobsList(out ANote: string): Boolean;
var
  I: Integer;
begin
  Inc(JobsListCalls);
  ANote := '';
  for I := 0 to System.Length(JobsTable) - 1 do
  begin
    if I > 0 then
      ANote := ANote + ', ';
    ANote := ANote + JobsTable[I];
  end;
  if ANote = '' then
    ANote := JobsEmptyNoteText;
  Result := True;
end;

function TFakeRuntimePort.JobsTick: Integer;
begin
  Inc(JobsTickCalls);
  Result := JobsTickResult;
  if Result < 0 then
    Result := 0;
end;

function TFakeRuntimePort.PermissionsList(out ANote: string): Boolean;
begin
  ANote := FakePermissionsNote;
  Result := True;
end;

function TFakeRuntimePort.PermissionsClear(AIndex: Integer;
  out ANote: string): Boolean;
begin
  FakePermissionsClearIndex := AIndex;
  Inc(FakePermissionsClearCalls);
  ANote := FakePermissionsNote;
  Result := True;
end;

function TFakeRuntimePort.MirrorPermissions(
  const AKeys: array of string): Boolean;
var
  I: Integer;
begin
  Result := FakeMirrorOk;
  FakeMirroredPermissions := nil;
  for I := 0 to High(AKeys) do
  begin
    System.SetLength(FakeMirroredPermissions, I + 1);
    FakeMirroredPermissions[I] := AKeys[I];
  end;
  Inc(FakeMirrorCalls);
  FakeMirrorCleared := False;
end;

function TFakeRuntimePort.ClearPermissions: Boolean;
begin
  FakeMirroredPermissions := nil;
  Inc(FakeMirrorCalls);
  FakeMirrorCleared := True;
  { R-B57：可预置失败，供「远端已清但本地镜像失败」回执门测。 }
  Result := FakeMirrorOk;
end;

function TFakeRuntimePort.PermissionsAccept(AIndex: Integer;
  out ANote: string): Boolean;
var
  I: Integer;
begin
  FakePermissionsAcceptIndex := AIndex;
  Inc(FakePermissionsAcceptCalls);
  ANote := FakePermissionsAcceptNote;
  { R-B52：模拟真桥语义——接受后待接受清单缩短（门测据此断言提示重算）。
    AIndex=0 只列出（不改），-1 全接受，n 接受第 n 条。 }
  if AIndex = -1 then
    FakePendingProjectRules := nil
  else if AIndex >= 1 then
    if AIndex <= System.Length(FakePendingProjectRules) then
    begin
      for I := AIndex - 1 to System.Length(FakePendingProjectRules) - 2 do
        FakePendingProjectRules[I] := FakePendingProjectRules[I + 1];
      System.SetLength(FakePendingProjectRules,
        System.Length(FakePendingProjectRules) - 1);
    end;
  Result := True;
end;

function TFakeRuntimePort.PermissionsRevoke(AIndex: Integer;
  out ANote: string): Boolean;
begin
  FakePermissionsRevokeIndex := AIndex;
  Inc(FakePermissionsRevokeCalls);
  ANote := FakePermissionsRevokeNote;
  { R-B52：撤销后该项目规则回到「待接受」——桩按一条恢复模拟。 }
  if (AIndex = -1) or (AIndex >= 1) then
    if System.Length(FakePendingProjectRules) < 8 then
    begin
      System.SetLength(FakePendingProjectRules,
        System.Length(FakePendingProjectRules) + 1);
      FakePendingProjectRules[System.Length(FakePendingProjectRules) - 1] :=
        'allow Exec "restored"';
    end;
  Result := True;
end;

{ R-B52：待接受清单桩——测试按需灌入文本（默认空 = 不提示）。 }
function TFakeRuntimePort.PendingProjectRules: TStringArray;
begin
  Result := FakePendingProjectRules;
end;

{ R-B58：已接受规则桩（可滚动面板门测用）。 }
function TFakeRuntimePort.PermissionsAcceptedRules: TStringArray;
begin
  Result := FakeAcceptedRules;
end;

{ R-B55：按原文接受桩——记录收到的原文清单，供门测断言「按看过的那批提交」。 }
function TFakeRuntimePort.PermissionsAcceptRules(const ARules: TStringArray;
  out ANote: string): Boolean;
var
  I, K, M: Integer;
begin
  FakeAcceptRules := Copy(ARules, 0, System.Length(ARules));
  Inc(FakeAcceptRulesCalls);
  ANote := FakeAcceptRulesNote;
  { 与真桥同语义：只接受仍在待接受清单里的那些（按原文匹配，非索引）。 }
  for I := 0 to High(ARules) do
  begin
    K := 0;
    while K < System.Length(FakePendingProjectRules) do
      if FakePendingProjectRules[K] = ARules[I] then
      begin
        M := K;
        while M < System.Length(FakePendingProjectRules) - 1 do
        begin
          FakePendingProjectRules[M] := FakePendingProjectRules[M + 1];
          Inc(M);
        end;
        if System.Length(FakePendingProjectRules) > 0 then
          System.SetLength(FakePendingProjectRules,
            System.Length(FakePendingProjectRules) - 1);
      end
      else
        Inc(K);
  end;
  Result := True;
end;

{ R-B54：项目 config 改动刷新桩——默认「无变化」；预置 Changed 即换清单。 }
function TFakeRuntimePort.RefreshProjectRules(
  out AChanged: Boolean): Boolean;
begin
  Inc(FakeProjectRefreshCalls);
  AChanged := FakeProjectRefreshChanged;
  if AChanged then
    FakePendingProjectRules := FakeProjectRefreshRules;
  Result := True;
end;

function TFakeRuntimePort.WorkflowListNote: string;
begin
  Result := FakeWorkflowListNote;
end;

function TFakeRuntimePort.WorkflowStatusNote(const AName: string): string;
begin
  System.SetLength(WorkflowStatusCalls, System.Length(WorkflowStatusCalls) + 1);
  WorkflowStatusCalls[System.Length(WorkflowStatusCalls) - 1] := AName;
  Result := FakeWorkflowStatusNote;
end;

function TFakeRuntimePort.StartWorkflowRun(const AName: string;
  out ANote: string): Boolean;
begin
  System.SetLength(WorkflowRunCalls, System.Length(WorkflowRunCalls) + 1);
  WorkflowRunCalls[System.Length(WorkflowRunCalls) - 1] := AName;
  if FakeWorkflowRunOk then
  begin
    ANote := FakeWorkflowRunNote;
    Result := True;
  end
  else
  begin
    ANote := FakeWorkflowRunNote;
    Result := False;
  end;
end;

function TFakeRuntimePort.TakeWorkflowResult(out ANote: string): Boolean;
begin
  ANote := FakeWorkflowResult;
  Result := ANote <> '';
  FakeWorkflowResult := '';
end;

function TFakeRuntimePort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

function TFakeRuntimePort.SaveUiFoldState(const AIds: array of string): Boolean;
begin
  Result := True;
end;

function TFakeRuntimePort.LoadNavStateJson: string;
begin
  Result := FakeNavJson;
end;

function TFakeRuntimePort.SaveNavStateJson(const AJson: string): Boolean;
begin
  NavSaveJson := AJson;
  Inc(NavSaveCalls);
  Result := True;
end;

function TFakeRuntimePort.TakeTreeFoldKeys: TuiFoldIdArray;
begin
  Result := TreeFoldKeys;
end;

function TFakeRuntimePort.SaveTreeFoldJson(const AJson: string): Boolean;
begin
  Result := True;
  System.SetLength(TreeFoldSaves, System.Length(TreeFoldSaves) + 1);
  TreeFoldSaves[System.Length(TreeFoldSaves) - 1] := AJson;
end;

function TFakeRuntimePort.WorkspaceInfo: TTuiWorkspaceInfo;
begin
  Result := Default(TTuiWorkspaceInfo);
end;

function TFakeRuntimePort.GetSessionRoot: string;
begin
  Result := '';
end;

function TFakeRuntimePort.GetSessionHome: string;
begin
  Result := '';
end;

function TFakeRuntimePort.GetQuitRequested: Boolean;
begin
  Result := False;
end;

function TFakeRuntimePort.RepoDiscover(const AStartPath: string): string;
begin
  System.SetLength(RepoDiscoverCalls, System.Length(RepoDiscoverCalls) + 1);
  RepoDiscoverCalls[System.Length(RepoDiscoverCalls) - 1] := AStartPath;
  Result := FakeRepoRoot;
end;

function TFakeRuntimePort.DiffQuery(const AWorkRoot, ARef: string;
  out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
begin
  System.SetLength(DiffQueryRoots, System.Length(DiffQueryRoots) + 1);
  DiffQueryRoots[System.Length(DiffQueryRoots) - 1] := AWorkRoot;
  System.SetLength(DiffQueryRefs, System.Length(DiffQueryRefs) + 1);
  DiffQueryRefs[System.Length(DiffQueryRefs) - 1] := ARef;
  if FakeDiffOk then
  begin
    AHunks := FakeDiffHunks;
    AError := '';
    Result := True;
  end
  else
  begin
    AHunks := nil;
    AError := FakeDiffError;
    Result := False;
  end;
end;

{ E2-T1 读面桩（见接口注）：只回预置、不抛；AByteLen 取预置文本实长
  （桩面自洽，超帽腿由 FakeReadStatus 直给）。 }
function TFakeRuntimePort.ReadFileText(const APath: string; ACap: Int64;
  out AText: string; out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
  out ANote: string): TuiFileReadStatus;
begin
  System.SetLength(ReadFileTextCalls, System.Length(ReadFileTextCalls) + 1);
  ReadFileTextCalls[System.Length(ReadFileTextCalls) - 1] := APath;
  AText := FakeReadText;
  AByteLen := System.Length(FakeReadText);
  AHasNul := FakeReadHasNul;
  AValidUtf8 := FakeReadValidUtf8;
  ANote := FakeReadNote;
  Result := FakeReadStatus;
end;

{ E3-T7-α 指纹桩（见接口注）：记路径，回预置；False 时两出参归零
  （与 TRuntimeBridge.StatFile 同契约，调用方无须区分真假桥）。 }
function TFakeRuntimePort.StatFile(const APath: string;
  out ASize, AMTime: Int64): Boolean;
begin
  System.SetLength(StatFileCalls, System.Length(StatFileCalls) + 1);
  StatFileCalls[System.Length(StatFileCalls) - 1] := APath;
  if FakeStatOk then
  begin
    ASize := FakeStatSize;
    AMTime := FakeStatMTime;
  end
  else
  begin
    ASize := 0;
    AMTime := 0;
  end;
  Result := FakeStatOk;
end;

function TFakeRuntimePort.WatchAdd(const APath: string): Boolean;
begin
  System.SetLength(WatchAddCalls, System.Length(WatchAddCalls) + 1);
  WatchAddCalls[System.Length(WatchAddCalls) - 1] := APath;
  Result := FakeWatchAddOk;
end;

function TFakeRuntimePort.WatchPoll(out APath: string;
  out AKind: TTuiWatchKind): Boolean;
var
  I: Integer;
begin
  APath := '';
  AKind := twkNone;
  Result := System.Length(WatchEventPaths) > 0;
  if not Result then
    Exit;
  APath := WatchEventPaths[0];
  if System.Length(WatchEventKinds) > 0 then
    AKind := WatchEventKinds[0];
  for I := 0 to System.Length(WatchEventPaths) - 2 do
    WatchEventPaths[I] := WatchEventPaths[I + 1];
  SetLength(WatchEventPaths, System.Length(WatchEventPaths) - 1);
  if System.Length(WatchEventKinds) > 0 then
  begin
    for I := 0 to System.Length(WatchEventKinds) - 2 do
      WatchEventKinds[I] := WatchEventKinds[I + 1];
    SetLength(WatchEventKinds, System.Length(WatchEventKinds) - 1);
  end;
end;

procedure TFakeRuntimePort.WatchRemove(const APath: string);
begin
  System.SetLength(WatchRemoveCalls, System.Length(WatchRemoveCalls) + 1);
  WatchRemoveCalls[System.Length(WatchRemoveCalls) - 1] := APath;
end;

{ E2-T1 写面桩（见接口注）：记路径+文本载荷，回预置 ok/note，不落盘；
  R25 真盘模式（FakeFileSaveToDisk）例外——逐字走 shipped 写面单源
  TuiFileSaveAtomic（runtimeport；§31 窄口体）真落盘。另：可选写面时延
  （在飞窗口）+ 写完计数 + 跨面序号（见字段注）。 }
function TFakeRuntimePort.FileSave(const APath, AText: string;
  out ANote: string): Boolean;
var
  LNote: string;
begin
  System.SetLength(FileSaveCalls, System.Length(FileSaveCalls) + 1);
  FileSaveCalls[System.Length(FileSaveCalls) - 1] := APath;
  System.SetLength(FileSaveTexts, System.Length(FileSaveTexts) + 1);
  FileSaveTexts[System.Length(FileSaveTexts) - 1] := AText;
  if FakeFileSaveDelayMs > 0 then
    MsSleep(UInt64(FakeFileSaveDelayMs));
  if FakeFileSaveToDisk then
  begin
    Result := TuiFileSaveAtomic(APath, AText, LNote);
    ANote := LNote;
  end
  else
  begin
    ANote := FakeFileSaveNote;
    Result := FakeFileSaveOk;
  end;
  Inc(FileSaveFinishes);
  Inc(FakeOpSeq);
  FileSaveFinishSeq := FakeOpSeq;
end;

{ E2-T1 外部编辑面桩（见接口注）：记路径+种子文本，回预置机械探测，
  不拉起编辑器、不落盘。 }
function TFakeRuntimePort.ExternalEditRun(const APath, ASeedText: string;
  ACap: Int64; out ANewText: string; out AExitCode: Integer;
  out AStale, ANewOverCap, ANewBad: Boolean; out ANote: string): Boolean;
begin
  System.SetLength(ExternalEditCalls, System.Length(ExternalEditCalls) + 1);
  ExternalEditCalls[System.Length(ExternalEditCalls) - 1] := APath;
  System.SetLength(ExternalEditSeeds, System.Length(ExternalEditSeeds) + 1);
  ExternalEditSeeds[System.Length(ExternalEditSeeds) - 1] := ASeedText;
  ANewText := FakeExternalNewText;
  AExitCode := FakeExternalExitCode;
  AStale := FakeExternalStale;
  ANewOverCap := FakeExternalOverCap;
  ANewBad := FakeExternalBad;
  ANote := FakeExternalNote;
  Result := FakeExternalEditOk;
end;

end.
