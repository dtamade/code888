{ IRuntimePort 测试替身（调用记录供断言）：门测共享夹具，产品端口单元不含测试代码。 }
unit tuitest.fakeport;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.fs.base,
  code888.session,
  code888.tui.foldpersist,
  code888.tui.port;

type
  { 测试桩：记录全部调用，供断言（t09：直实现四窄口；旧别名兼容保留）。 }
  TFakeRuntimePort = class(TInterfacedObject, IRunPort, ISnapshotPort, IFoldPort,
    ITreeFoldPort, IWorkspacePort, IRuntimePort, IWorkspaceRead)
  public
    RunCalls: array of string;
    CancelCalls: Integer;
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
    { P2-6 jobs 宿主节拍泵桩（调用计数 + 预置收割数；默认 0=空表零行为）。 }
    JobsTickCalls: Integer;
    JobsTickResult: Integer;
    { P2-10 jobs slash 只读面桩表（内存真源 + 列表调用计数）。 }
    JobsTable: array of string;
    JobsListCalls: Integer;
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
    function PollConfirm(out ATool, AReason: string): Boolean;
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    { F-F：always 批准应答（批准 + Always 置位语义；桩面记一笔批准，
      与 TRuntimeBridge.AnswerConfirmAlways 同形，旧 IRuntimePort 组合口径） }
    procedure AnswerConfirmAlways;
    function ListRecent: TSessionMetaArray;
    function ListDir(const ABase: string): TDirEntryArray;
    function ListDirFailed: Boolean;
    { P3-bptui：断点面三法（IRunPort 写二 + ISnapshotPort 读一；
      P2-47 加显式 enabled 入口，桩记 enabled 位）。 }
    function BreakpointSet(const ATool, AInput: string;
      out ANote: string): Boolean;
    function BreakpointSetEnabled(const ATool, AInput: string;
      AEnabled: Boolean; out ANote: string): Boolean;
    function BreakpointClear(const AId: string;
      out ANote: string): Boolean;
    function BreakpointList(out ANote: string): Boolean;
    { P2-10 jobs slash 只读面桩（JobsTable 内存真源行文 `id state beat`；
      空表即 'no background jobs'，与桥同文）。 }
    function JobsList(out ANote: string): Boolean;
    { P3-panel row5：cap 回执桩（FakeBpCapped 预置，默认 False=不灰）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵桩（记一笔调用，回预置收割数）。 }
    function JobsTick: Integer;
    function TakeFoldIds: TuiFoldIdArray;
    procedure SaveUiFoldState(const AIds: array of string);
    function TakeTreeFoldKeys: TuiFoldIdArray;
    procedure SaveTreeFoldJson(const AJson: string);
    function WorkspaceInfo: TTuiWorkspaceInfo;
    function GetSessionRoot: string;
    function GetSessionHome: string;
    function GetQuitRequested: Boolean;
    function RepoDiscover(const AStartPath: string): string;
    function DiffQuery(const AWorkRoot, ARef: string;
      out AHunks: TWorkspaceDiffHunkArray; out AError: string): Boolean;
  end;

implementation

constructor TFakeRuntimePort.Create;
begin
  inherited Create;
  FakeBpSetOk := True;
  FakeBpClearOk := True;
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
begin
  ATool := FakeConfirmTool;
  AReason := FakeConfirmReason;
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
  P2-47：显式 enabled 入口记 `tool#10input#10on|off`，BreakpointSet
  薄转发恒 on。
  P2-54 单源：记键经 `TuiBreakpointSetPayloadBuildEx`（与 picker/loop
  同编解码，不手拼 on|off 后缀）。 }
function TFakeRuntimePort.BreakpointSet(const ATool, AInput: string;
  out ANote: string): Boolean;
begin
  Result := BreakpointSetEnabled(ATool, AInput, True, ANote);
end;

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
  ANote := 'absent (idempotent)';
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
    ANote := 'no background jobs';
  Result := True;
end;

function TFakeRuntimePort.JobsTick: Integer;
begin
  Inc(JobsTickCalls);
  Result := JobsTickResult;
  if Result < 0 then
    Result := 0;
end;

function TFakeRuntimePort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

procedure TFakeRuntimePort.SaveUiFoldState(const AIds: array of string);
begin
end;

function TFakeRuntimePort.TakeTreeFoldKeys: TuiFoldIdArray;
begin
  Result := TreeFoldKeys;
end;

procedure TFakeRuntimePort.SaveTreeFoldJson(const AJson: string);
begin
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

end.
